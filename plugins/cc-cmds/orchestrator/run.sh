#!/usr/bin/env bash
# Autonomous pipeline driver.
#
# Owns the stage state machine so that the resource that runs out (the model
# budget) is not also the resource that has to notice it ran out and retry. A
# shell loop's control flow costs zero tokens, so it survives an exhausted
# model budget and can back off, wait, and re-dispatch. A model-owned loop
# cannot: its self-resume path is the very thing that is unavailable.
#
# Contracts this file consumes read-only:
#   plugins/cc-cmds/skills/_common/pipeline-sidecar.md   grant/ledger/halt schemas,
#                                                        the closed row series,
#                                                        artifact predicates,
#                                                        the four termination classes
#   plugins/cc-cmds/skills/_common/sidecar.md  §1         path/slug derivation,
#                                                        provenance guard, atomic write
#   plugins/cc-cmds/skills/_common/verification.md §6     two-command boundary gate
#
# Two rules govern everything below:
#
#   1. The driver's input from a stage is exactly two things — that the process
#      ended, and what it left on disk. Stage prose is NEVER parsed for control
#      flow. Not the report body, not the Korean summary, not the next-step line.
#   2. The driver writes the run ledger; nothing else does. Stages emit
#      structured output and halt records; the driver transcribes.
#
# Usage:
#   run.sh --manifest <abs-path> [--run-id <id>] [--replan]
#   run.sh --manifest <abs-path> --preflight
#   run.sh --doc <abs-path> [--run-id <id>] [--replan]
#
# `--preflight` runs the kickoff checks of a frozen manifest — the manifest
# check, the base branches and the cutpoint ceiling of a target with no
# `origin` — and ends with 0 before anything of the run exists. The seat calls
# it before the immediate start, where a refusal can still be acted on.
#
# THERE IS NO `--detach`. The run is driven by the main session's model — the
# router — and detaching would put the deciding turn somewhere nobody can see.
# Visible progress and an interruptible terminal are the reason for that shape,
# and a detach flag is the one thing that would silently undo it.
#   run.sh --self-check
#
# THERE IS NO RESUME EITHER, and that is the other thing this block has to say
# out loud. Pointing this script at a run id whose ledger already carries
# segments does NOT continue that run: it plans a fresh one from generation 1,
# under different segment ids, on a base the earlier plan never used. Naming
# only `--doc` and `--run-id` here left "continue this run" and "start a new
# one" indistinguishable at the call site, and the second reading is the one
# that re-implements work already merged. Such an invocation is REFUSED unless
# `--replan` says the second plan was meant.
#
# Exit codes:
#   0 — run reached DONE, or --self-check passed
#   1 — hard stop (foreign grant, unreadable contract state)
#   2 — invalid invocation, including a run id the ledger already planned
#       without `--replan`
#   3 — interpreter floor not met

# ---------------------------------------------------------------------------
# Interpreter floor. This block is deliberately the first executable code and
# is written in bash-3.2 syntax, because its whole job is to evaluate correctly
# on the interpreter it may have to reject. `#!/usr/bin/env bash` resolves to
# 5.x on an interactive PATH and to macOS's stock 3.2.57 under a sanitized one,
# so the floor is 3.2 and every construct below stays inside it: no `wait -n`,
# no `declare -A`, no `mapfile`, no `${x^^}`.
# ---------------------------------------------------------------------------
if [ -z "${BASH_VERSINFO+set}" ]; then
  echo "run.sh: requires bash (BASH_VERSINFO unset — not a bash interpreter)" >&2
  exit 3
fi
if [ "${BASH_VERSINFO[0]}" -lt 3 ] || { [ "${BASH_VERSINFO[0]}" -eq 3 ] && [ "${BASH_VERSINFO[1]}" -lt 2 ]; }; then
  echo "run.sh: requires bash >= 3.2, found ${BASH_VERSION}" >&2
  exit 3
fi

# The CLI binary is resolved from the INHERITED PATH, before normalization —
# it does not live in a system directory. `cc` and `claude` are shell functions
# in the user's interactive rc, so a non-interactive `bash -c claude` resolves
# to something else entirely (`cc` resolves to the C compiler); the driver must
# hold an absolute path and call it directly.
# This file's own directory. Defined here rather than beside its first consumer
# because two consumers now sit hundreds of lines apart, and a path variable
# defined after its first use is set to the empty string on that path — which
# resolves to the filesystem root and fails somewhere else entirely.
#
# A source path that is already a clean absolute name — leading `/`, no empty,
# `.` or `..` component, no trailing slash — of an existing directory is the
# answer `cd … && pwd` would print, so it is taken as it is and the two forks of
# the substitution are spent only on every other spelling.
ORCH_DIR=${BASH_SOURCE[0]}
case "$ORCH_DIR" in
  /*/*) ORCH_DIR=${ORCH_DIR%/*} ;;
  *) ORCH_DIR="" ;;
esac
case "$ORCH_DIR" in
  ""|*//*|*/./*|*/../*|*/.|*/..|*/) ORCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ;;
  *) [ -d "$ORCH_DIR" ] || ORCH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ;;
esac

# The shared liveness predicates, sourced for ONE function here:
# `cc_proc_fingerprint`. `stage_spawn` used to re-spell the fingerprint capture
# inline — the same `ps -o lstart=` + `sed` the gate also re-spelled — and three
# spellings of a compared string are three ways for a compare to fail silently.
# `liveness.sh` guards its `readonly` so the gate, which sources this file and
# then sources `liveness.sh` itself, is not aborted by a second source.
# shellcheck source=/dev/null
. "$ORCH_DIR/liveness.sh"

# The run-complete cleanup routine and the gate's ledger readers it shares
# (`gate_rows`, `gate_row_field`, `gate_pending_approval_ids`). Defined there
# once for both processes: the gate sources this file, so it gets them here.
# shellcheck source=/dev/null
. "$ORCH_DIR/worktree-cleanup.sh"

# The enforcement-surface classifier, for the `강제 표면` field of a planned
# segment row. Sourced in a child shell, as the gate's `gate_es` does, so the
# hook's library adds nothing to this file's top level; a library that cannot
# be loaded stamps `판정불가`, never `없음`.
run_surface_stamp() {  # run_surface_stamp [<declared path>…]
  local v
  if v=$(
      # shellcheck source=/dev/null
      . "$(dirname "$ORCH_DIR")/hooks/enforcement-surfaces.sh" 2>/dev/null || exit 2  # lint-harness-global-collisions: child-shell
      command -v es_stamp >/dev/null 2>&1 || exit 2
      es_stamp "$@"
    ) && [ -n "$v" ]; then
    printf '%s' "$v"
  else
    printf '%s' '판정불가'
  fi
}

# The account router. Its top level is function definitions and guarded
# `readonly` constants only, because the gate sources this file on every entry
# and inherits whatever the router puts at top level. This driver calls
# `route_inventory_check` and `route__jq_lib`, from `rundir_init`, to check
# the run's inventory baseline. `stage_spawn` resolves every launch through
# `route_resolve`, which routes only when `run_routed` (below) is defined and
# true for this run, so a shell that sources `route.sh` alone can never turn
# routing on.
# shellcheck source=/dev/null
. "$ORCH_DIR/route.sh"

# The deadline arithmetic the kickoff resolved the first deadline with. The
# manifest check reads the `재킥오프` row's `길이` through `dr_duration_seconds`,
# so the row the kickoff froze is judged by the same arithmetic that wrote it.
# Functions and plain assignments only, so sourcing it twice is harmless.
# shellcheck source=/dev/null
. "$ORCH_DIR/deadline-resolve.sh"

CLI_BIN="${CC_CLAUDE_BIN:-}"
if [ -z "$CLI_BIN" ]; then
  CLI_BIN=$(command -v claude 2>/dev/null || true)
fi

# Normalize PATH so every utility below resolves the same way whether the run
# was started from an interactive shell or from a detached one. /sbin and
# /usr/sbin are included because `sysctl` — the sleep discriminator's only
# input — lives there.
#
# The system prefixes go FIRST and the inherited PATH is kept behind them. The
# first half is the normalization: `git`, `sed`, `shasum` and `sysctl` resolve
# to the system copy no matter who started the run. The second half is what an
# earlier form dropped, and dropping it cost more than it bought — the tools the
# ACTS name are not system tools. `gh` and `terraform` live under the Homebrew
# prefix on macOS and under /usr/local/bin on most Linux hosts, so a run whose
# cutpoint reached `PR` could not perform a single terminal act: the gate passed
# it, the rules passed it, and the shell then reported `gh: command not found`
# with rc=127 AFTER the pass row was already in the ledger. Spelling the
# absolute path was not a way out either, because the grading table read argv0
# verbatim and answered `등급 미상` for it.
PATH="/usr/bin:/bin:/usr/sbin:/sbin${PATH:+:$PATH}"
export PATH

# Normalize the LOCALE for the same reason, and split it across two categories
# rather than setting one value, because the two categories want opposite things.
#
#   LC_CTYPE  — must be UTF-8. Every vocabulary this driver compares is Korean:
#               park reasons, ledger keys, manifest field names, cutpoint tokens.
#               A detached run inherits no LANG at all, and an interpreter that
#               classifies those bytes as invalid characters does not fail
#               loudly — it fails by not matching, which is this driver's worst
#               failure shape. Measured on a CI runner: a `case` arm lookup
#               reported five arms for every Korean token and one for each ASCII
#               token, and a heading regex stopped matching its own heading.
#   LC_COLLATE — must be C. The target-map digest sorts rows and then hashes
#               them, and a locale-dependent sort makes that digest depend on
#               who computed it. The kickoff computes it interactively and the
#               driver compares it detached, so a collation difference between
#               those two environments would reject a manifest nobody tampered with.
#
# `LC_ALL` is cleared first because it overrides both. The UTF-8 locale is
# CHOSEN from what the host actually has rather than pinned: a name the host does
# not carry falls back to C silently, which is the very state being escaped.
# `LC_ALL` first, and on the measured runner this line was the whole of the fix:
# that host already had `LC_CTYPE=en_US.UTF-8` and an `LC_ALL` overriding it.
unset LC_ALL
ORCH_UTF8_LOCALE=""
ORCH_LOCALE_SOURCE=""
# `locale -a` is read ONCE into a variable, and the match below does not use
# `grep -q`. Under `set -o pipefail` a `-q` grep exits on its first match, the
# writer on the left takes SIGPIPE, and the PIPELINE reports failure even though
# the match succeeded — so the `if` is false exactly when the answer is yes.
# Measured: standalone the driver selected `en_US.UTF-8`; sourced into a harness
# that had already turned on `pipefail` the same loop selected nothing, and the
# fallback below quietly covered for it.
#
# The whole-line match is a `case` on the list with a newline on each side, so
# a name is found only as a complete line, as `grep -x` found it, without a
# pipeline per candidate.
_locales=$(locale -a 2>/dev/null || printf '')
_locales=$'\n'"$_locales"$'\n'
for _loc in en_US.UTF-8 C.UTF-8 en_US.utf8 C.utf8; do
  if case "$_locales" in *$'\n'"$_loc"$'\n'*) true ;; *) false ;; esac; then
    ORCH_UTF8_LOCALE="$_loc"; ORCH_LOCALE_SOURCE="선택"
    break
  fi
done
unset _loc _locales
if [ -z "$ORCH_UTF8_LOCALE" ]; then
  # Nothing offered by `locale -a`. That happened on a real runner whose
  # `LC_CTYPE` was nevertheless a UTF-8 locale, so an inherited value that
  # already ends in UTF-8 is accepted rather than overwritten with a name the
  # host may not carry. Recorded as INHERITED so the two cases stay
  # distinguishable in the diagnostic — a selection that silently did nothing
  # reads identically to one that worked.
  case "${LC_CTYPE:-${LANG:-}}" in
    *UTF-8|*utf-8|*UTF8|*utf8)
      ORCH_UTF8_LOCALE="${LC_CTYPE:-$LANG}"; ORCH_LOCALE_SOURCE="상속" ;;
  esac
fi
if [ -n "$ORCH_UTF8_LOCALE" ]; then
  LANG="$ORCH_UTF8_LOCALE"
  LC_CTYPE="$ORCH_UTF8_LOCALE"
  export LANG LC_CTYPE
fi
LC_COLLATE="C"
export LC_COLLATE

# Host-OS injection seam — tests inject CC_CMDS_ORCH_HOST_OS to drive the
# Darwin-vs-non-Darwin branches uniformly across CI legs (positive injection
# rather than a negative-framed skip). Default = uname -s for normal use.
# Same spelling convention as the notification helper's seam, deliberately.
# bash's own `OSTYPE` names the two hosts this driver knows (`darwin…`,
# `linux…`) with the answer `uname -s` gives for them; any other value asks
# `uname`.
if [ -n "${CC_CMDS_ORCH_HOST_OS:-}" ]; then
  ORCH_HOST_OS=$CC_CMDS_ORCH_HOST_OS
else
  case "${OSTYPE:-}" in
    darwin*) ORCH_HOST_OS=Darwin ;;
    linux*) ORCH_HOST_OS=Linux ;;
    *) ORCH_HOST_OS=$(uname -s) ;;
  esac
fi

set -euo pipefail

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
# Rungs per identity: how many steps the S7 ladder has before `사다리 R4`. The
# kickoff defaults expose it as the `ladder-rungs` knob. It no longer sizes the
# re-implementation cycle cap below.
readonly LADDER_RUNGS=4
# The re-implementation cycle cap — the gate and the driver read this one value.
# A segment whose `cycle` rows reach it gets one lead fix and one re-check review
# instead of another implementation, so with the re-check its `cycle` rows reach
# this cap + 1. Defined after LADDER_RUNGS so that stays the first readonly.
readonly REIMPL_CYCLE_CAP=2
# The re-check rounds after the first re-check — the gate and the driver read
# this one value. A re-check that still leaves findings sends the segment round
# the ladder again (a lead fix, or a re-convergence and a re-implementation)
# until its re-check reviews exceed this + 1; then the segment parks with one
# residual issue.
readonly RECHECK_ROUND_CAP=2
# Generations. A re-plan is allowed to happen; a run that keeps re-planning is a
# run that never lands anything, and the second generation is where that becomes
# visible rather than the tenth.
readonly GENERATION_MAX=2
readonly BACKOFF_START_SECONDS=60
readonly BACKOFF_FACTOR=2
readonly BACKOFF_MAX_SLEEP_SECONDS=1800  # per-sleep ceiling
# The wall-clock cap on the whole backoff ladder. The design's residual item on
# limit-exhaustion envelope shape was waived unverified, and its stated failure
# impact is that an envelope-less stall makes an unbounded backoff mandatory to
# bound. Adopting the cap up front covers both branches of that item, so the
# ladder terminates whichever way the envelope turns out to behave.
# How many times ONE answered judgment may drive a re-attachment. The answer
# leaves the candidate list only when a stage re-submits the judgment, and that
# re-submission is instructed in prose — a stage that reads the instruction and
# does not act on it comes back as the same candidate next cycle, forever.
readonly REDISPATCH_MAX=2
# How many times one stage that ended its turn in prose is resumed with the
# continue message before it parks. Counted apart from REDISPATCH_MAX: that cap
# bounds re-attachments driven by an answer, this one bounds re-attachments
# driven by an unmet artifact predicate, and the gate reads the same value.
readonly CONTINUE_MAX=2
readonly BACKOFF_WALLCLOCK_CAP_SECONDS=21600   # 6h, then park
# Consecutive silent polls before a live stage is classed as the limit shape.
#
# Measured (90,584 inter-entry gaps across 40 transcripts): p50 1.4s, p90 26s,
# p95 46s, p99 366s, max 3581s. The tail is heavy and the two populations —
# healthy-but-quiet and actually-stalled — OVERLAP, so no count separates them.
# The corpus is also the wrong population by construction: those are interactive
# sessions where a long gap is human think-time, which makes the tail an upper
# bound on the headless case rather than a measurement of it. One headless
# observation sat silent for 45s while healthy.
#
# So this is a cheap early filter, NOT a classifier, and it is affordable to be
# wrong: a misclassified healthy stage does not get killed, it gets backed off —
# the driver waits in escalating intervals and still collects the stage when it
# finishes. A signal is only sent at the backoff cap, and never at all to a
# stage that is not boundary-idempotent.
#
# 6 × the 10s poll = 60s, covering ~96% of that inflated corpus. The real bound
# on a stage that grows without producing is the wall-clock deadline and the run
# cycle budget, not this number.
readonly STALL_SILENT_POLLS=6
readonly WORKTREE_INFIX="-run-"          # reserved; also the boundary gate's exception pattern
readonly LOCK_BUSY_EXIT=75               # EX_TEMPFAIL from lockf -t 0

# Terminal literals. These are fixed bytes inside skill text, which is what
# makes them safe as wire format — unlike the next-step lines those skills also
# emit, which are model-authored prose.
readonly LIT_AUDIT_TERMINAL='이 명령은 여기서 종료합니다. 추가 리뷰 라운드는 없습니다.'
readonly LIT_RECONVERGE_TERMINAL='재수렴을 종료합니다. 판정은 여기까지이며 추가 패스는 없습니다.'
# The first sentence of the attended `design` skill's freeze notice, byte for
# byte — so the same literal marks a freeze whether a seat or a stage did it.
readonly LIT_DESIGN_TERMINAL='설계 문서를 동결했습니다.'
# The last line of the base split stage (`design-base-unattended --split`).
readonly LIT_SPLIT_TERMINAL='베이스 분할을 마쳤습니다.'
# The last line of the run-scope visual stage (`visual-unattended`).
readonly LIT_VISUAL_TERMINAL='시각 디자인을 검토 통과로 확정했습니다.'
# The last line of the run-scope visual stage when it hands a design system it
# made, or one waiting for a person, to the publish stage instead of screens.
readonly LIT_VISUAL_DS_TERMINAL='디자인 시스템을 사람 확인으로 넘겼습니다.'
# The last line of the run-scope visual publish stage
# (`visual-publish-unattended`).
readonly LIT_VISUAL_PUBLISH_TERMINAL='시각 발행 단계를 마쳤습니다.'

# ---------------------------------------------------------------------------
# Logging. Redirection is not about survival — a driver without it survives a
# hangup and then goes blind, because every write to the revoked tty fails. On
# a recovery model built on log evidence that is worse than dying.
# ---------------------------------------------------------------------------
LOG_FILE=""

log()  { printf '%s [run] %s\n' "$(now_iso)" "$*" >&2; }
# The gate turns GATE_HALT_REFUSE_CAPTURE on around a content check of an
# automatic halt answer, so the refusal's own text can go on its ledger row.
# `WARN_COUNT` counts the warnings this shell printed, so a check can tell
# whether a stretch of it spoke (`check_manifest` caches only a silent pass).
# Every read defaults it to 0: a shell that holds `warn` without this
# assignment (a test seam that clears sourced variables) runs under `set -u`.
WARN_COUNT=0
warn() {
  WARN_COUNT=$(( ${WARN_COUNT:-0} + 1 ))
  printf '%s [run][warn] %s\n' "$(now_iso)" "$*" >&2
  [ "${GATE_HALT_REFUSE_CAPTURE:-0}" != 1 ] || GATE_HALT_REFUSE_WHY="$*"
  return 0
}
die()  { printf '%s [run][stop] %s\n' "$(now_iso)" "$*" >&2; exit 1; }

now_iso()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
now_epoch() { date -u +%s; }

# ---------------------------------------------------------------------------
# Platform contract — darwin only, expressed as a seam rather than as a skip.
#
# Every environment measurement this driver rests on was taken on darwin: the
# advisory lock, the process-group behaviour of `set -m`, the boot-time source,
# and the very notion of a machine sleeping. Nothing was measured on Linux, so
# a portability layer today would import a bundle of environment claims about a
# second platform that nobody has checked — which is precisely the defect class
# the environment-measurement step exists to prevent.
#
# The refusal is at ENTRY, not a degraded path. A driver that silently does
# less is the failure mode this whole design is built to prevent, and a run
# that lost its detachment or its lock while reporting success would be exactly
# that.
#
# What the seam buys is that "darwin only" costs no coverage. Selection logic —
# which lock, which clock, which resume row, and the refusal itself — is driven
# by the seam and is therefore verifiable on any runner by injection. Only the
# claims that need a real kernel (reparenting under `set -m`, contention on the
# lock, a boot clock across a sleep) require the darwin leg.
#
# Linux is NOT closed; it is unmeasured. Opening it means re-running the
# environment-measurement step there and recording observations matching the
# darwin ones — until then, the non-darwin arm of this seam stays a refusal.
# ---------------------------------------------------------------------------
platform_refuse() {
  cat >&2 <<EOF
run.sh: 이 드라이버는 darwin 전용입니다 (관측된 호스트: ${ORCH_HOST_OS}).

리눅스 지원은 닫힌 것이 아니라 **재지 않은 것**입니다. 이 드라이버가 기대는
환경 사실 — 권고 잠금의 경합 거동, \`set -m\`의 프로세스 그룹 재부모화,
부팅 시각 소스, 절전이라는 개념 자체 — 은 전부 darwin에서만 실측됐습니다.
잰 적 없는 플랫폼에서 조용히 덜 동작하는 것보다 진입에서 거부하는 편이 낫습니다.

여는 조건: 그 플랫폼에서 환경 실측 선행 단계를 다시 돌리고 대응 관측을 남길 것.
테스트는 CC_CMDS_ORCH_HOST_OS 로 분기를 주입해 어느 러너에서도 검증합니다.
EOF
  return 4
}

# Source selection is seam-driven, so it is exercised under injection on any
# runner. Whether the selected binary EXISTS is a separate question, and it is
# one only the darwin leg can answer. The platform test and the boot and wake
# sources live in `liveness.sh`, which the watcher and the status line source
# without this file.
lock_tool()  { platform_supported && printf '/usr/bin/lockf' || printf ''; }

# ---------------------------------------------------------------------------
# Path and slug derivation (sidecar.md §1.1), keyed on the DOCUMENT's own
# location and never on the cwd.
# ---------------------------------------------------------------------------
# SLUG is RUN identity — worktree paths, segment branch names, review report
# names. DOC_SLUG is DOCUMENT identity, and it exists because exactly one path
# the shared contract owns stays document-keyed: the audit sidecar the artifact
# predicate reads. One variable carrying both meanings is unsatisfiable — the
# document entry set it document-derived and the manifest entry set it to the
# run id, so whichever value went in, the other consumer read the wrong path.
DOC=""; DOC_DIR=""; DOC_KEY=""; SLUG=""; DOC_SLUG=""; BASE=""; RUN_ID=""; RUN_DIR=""
LEDGER=""; GRANT=""; REPORT=""
# How this run's rows are found inside the ledger. Resolved once at startup by
# `ledger_scope_resolve`, BEFORE `ledger_init` can append this run's heading —
# after that append the question it answers is no longer askable. Empty means
# "not resolved", which every reader below treats as the block form, so a caller
# that never resolves reads exactly what it read before.
LEDGER_SCOPE=""

derive_paths() {
  # Document-derived paths. Retained for the degenerate case — a run that names
  # only a document — and for the ONE path the shared contract deliberately
  # keeps document-keyed: the audit sidecar an artifact predicate reads.
  DOC_DIR=$(cd "$(dirname "$DOC")" && pwd)
  local top
  top=$(cd "$DOC_DIR" && git rev-parse --show-toplevel 2>/dev/null || true)
  if [ -n "$top" ] && [ "${DOC_DIR#"$top"}" != "$DOC_DIR" ]; then
    # Branch A. The document key keeps the per-worktree root; <base> is the
    # repository's MAIN worktree root, so every linked worktree of one repo
    # resolves to one sidecar location instead of N.
    DOC_KEY="${DOC#"$top"/}"
    BASE=$(dirname "$(cd "$DOC_DIR" && git rev-parse --path-format=absolute --git-common-dir)")
  else
    # Branch B. No repository resolves; nothing to collapse.
    DOC_KEY="${DOC#/}"
    BASE="$DOC_DIR"
  fi
  SLUG=$(printf '%s' "${DOC_KEY%.md}" | tr '/' '-')
  DOC_SLUG="$SLUG"
  GRANT="$BASE/docs/pipeline-grant/$SLUG.md"
  LEDGER="$BASE/docs/pipeline-run/$SLUG.md"
}

# ---------------------------------------------------------------------------
# Manifest — the run's own contract, and the thing a run is ABOUT
#
# Everything below used to be derived from a design document, which is why a run
# that starts from a pull request or from a bare intent could not start at all:
# the identifier, the authorization path, the ledger, the report and every
# remediation target had nothing to derive from. The manifest supplies them, and
# a document becomes one optional element inside it.
# ---------------------------------------------------------------------------
MANIFEST=""; ANCHOR_KIND=""; ANCHOR_KEY=""

# ---------------------------------------------------------------------------
# Manifest memo — the file parsed ONCE per process, on request.
#
# A gate call read the same manifest file some forty times before reaching its
# verb — every `manifest_field` was an `awk` over the whole file, every
# `target_field` a `grep` plus a `tr | sed | sed` chain — and that re-reading
# was the largest single item of the fixed per-call preamble. The memo below is
# one `awk` pass that records every value the readers extract, and the readers
# answer from it with shell expansions and no child process.
#
# WHAT IS CACHED IS THE PARSE, NEVER A VERDICT. Every check in `check_manifest`
# still runs, in the same order, on every gate entry; it merely runs on bytes
# read at one moment instead of forty. Each reader produces the SAME BYTES the
# file-reading form produced — first match, trailing whitespace, absence as
# empty output — and the file-reading form is kept as the fallback so that any
# caller which never took a snapshot (the driver itself) is unchanged.
#
# OPT-IN AND KEYED TO THE PATH. Nothing here fires unless `manifest_snapshot_take`
# was called, and a reader uses the memo only while `MANIFEST_MEMO_PATH` equals
# the current `MANIFEST`. A process that changes `MANIFEST` after the snapshot
# falls back to the file for the new path rather than answering from the old
# one. The gate takes the snapshot once, after it has normalized the path and
# before `check_manifest`, which is the first reader.
#
# THE MEMO IS A FLAT TEXT, NOT AN ARRAY. This file runs on bash 3.2, so there
# is no associative array to hold it; each record is one line, `<tag><TAB>…`,
# and a lookup is a `case`/`${var#…}` on the whole text. The text starts with a
# newline so the first record is addressable the same way as every other.
#
# BUILT IN A SUBSHELL, READ IN ANY. Command substitution runs in a child that
# cannot assign the parent's variables, so the snapshot is taken by the caller
# in its own shell; readers running inside a `$( … )` inherit the memo, which
# is why the snapshot has to precede the first such call.
# ---------------------------------------------------------------------------
MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""; MANIFEST_MEMO_GEN=0

manifest_snapshot_take() {
  # One pass. Record tags:
  #   K            kind token present
  #   N <n>        count of lines equal to `## 인가`
  #   H <text>     lines 2..8 joined by spaces (what `manifest_header` prints)
  #   HF <k> <v>   the LAST `[; ]k=` occurrence in that header text, up to `;`
  #   F <s> <k> <v> first `**k**: v` inside the FIRST `## s` section
  #   T <row>      every `- \`target\`` row, in order
  #   R <line>     every `**…**: 켬|끔` line, in order
  #   P <row>      every `- \`사전 인가\`` row, in order
  #   AW <row>     every `- \`자동 채택\`` row anywhere, in order
  #   AA <row>     `- \`자동 채택\`` rows inside the first `## 인가` only
  #   DR <row>     every `- \`설계 로스터\`` row anywhere, in order
  #   C <row>      every `- \`종료 절\`` row, in order
  #   BP <row>     every `- \`베이스 발행\`` row anywhere, in order
  #   BD <row>     every `- \`베이스 설계\`` row anywhere, in order
  #   PL <row>     every `- \`선행 착지\`` row anywhere, in order
  #   RK <row>     every `- \`재킥오프\`` row anywhere, in order
  #   AC <row>     every `- \`적용 프로브 코드\`` row anywhere, in order
  #   AK <row>     every `- \`적용 점검\`` row anywhere, in order
  #   LA <row>     every `- \`라벨 인정\`` row anywhere, in order
  #   PA <row>     every `- \`플러그인 허용\`` row anywhere, in order
  #   FA <row>     every `- \`계정 이전 허용\`` row anywhere, in order
  #   UR <row>     every `- \`급한 런\`` row anywhere, in order
  #   RE <row>     every `- \`수리 사건\`` row anywhere, in order
  #   VP <row>     every `- \`리뷰 PR\`` row anywhere, in order
  #   VG <row>     every `- \`리뷰 게시\`` row anywhere, in order
  #   VD <row>     every `- \`리뷰 깊이\`` row anywhere, in order
  #   VF <row>     every `- \`리뷰 문면\`` row anywhere, in order
  #   ST <row>     every `- \`출처 티켓\`` row anywhere, in order
  #   SA <row>     every `- \`강제 표면 승인\`` row anywhere, in order
  #   VS <row>     every `- \`확인 스크립트\`` row anywhere, in order
  #   J <line>     every line of the fenced JSON block under `## 실행 계획`, in
  #                order — the lines `manifest_plan_json`'s file form prints
  #
  # Each take moves `MANIFEST_MEMO_GEN`, so a value derived from the memo and
  # kept in this process (`rule_setting_load`) knows it is stale.
  MANIFEST_MEMO_PATH=""; MANIFEST_MEMO=""
  MANIFEST_MEMO_GEN=$(( ${MANIFEST_MEMO_GEN:-0} + 1 ))
  precache_reset
  [ -n "$MANIFEST" ] && [ -f "$MANIFEST" ] || return 0
  # A caller that turned the run directory's cache on gets the memo from it when
  # the cache was written from these same manifest bytes (`precache_load`).
  if [ "$PRECACHE_ON" = 1 ] && precache_load; then
    MANIFEST_MEMO_PATH="$MANIFEST"
    return 0
  fi
  MANIFEST_MEMO="
$(LC_ALL=C awk '
    BEGIN { n_auth = 0; hdr = ""; cur = ""; ina = 0 }
    # The plan block, by the rules of `manifest_plan_json`: from a
    # `## 실행 계획` line, the lines between the first ```json fence and the
    # next ``` fence, ending early at the next `## ` heading.
    !jdone {
      if ($0 == "## 실행 계획") jin = 1
      else if (jin && /^## /) jdone = 1
      else if (jin && !jf && /^```json/) jf = 1
      else if (jin && jf && /^```/) jdone = 1
      else if (jin && jf) print "J\t" $0
    }
    index($0, "cc-run-manifest v1") > 0 { kind = 1 }
    NR >= 2 && NR <= 8 { hdr = hdr $0 " " }
    /^## / {
      s = substr($0, 4)
      if ($0 == "## 인가") n_auth++
      # A duplicated section header closes the section: the per-call readers
      # stop at the next `## ` line, so only the first instance ever answers.
      if (s in seen) { cur = ""; ina = 0 } else { seen[s] = 1; cur = s; ina = ($0 == "## 인가") }
      next
    }
    /^\*\*/ && cur != "" {
      p = index($0, "**: ")
      if (p > 1) {
        k = substr($0, 3, p - 3)
        if (!((cur SUBSEP k) in fseen)) { fseen[cur SUBSEP k] = 1; print "F\t" cur "\t" k "\t" substr($0, p + 4) }
      }
    }
    /^\*\*[^*]+\*\*: (켬|끔)$/ { print "R\t" $0 }
    index($0, "- `target`") == 1 { print "T\t" $0 }
    index($0, "- `사전 인가`") == 1 { print "P\t" $0 }
    index($0, "- `자동 채택`") == 1 { print "AW\t" $0; if (ina) print "AA\t" $0 }
    index($0, "- `설계 로스터`") == 1 { print "DR\t" $0 }
    index($0, "- `종료 절`") == 1 { print "C\t" $0 }
    index($0, "- `베이스 발행`") == 1 { print "BP\t" $0 }
    index($0, "- `베이스 설계`") == 1 { print "BD\t" $0 }
    index($0, "- `세그먼트 입양`") == 1 { print "AD\t" $0 }
    index($0, "- `머지 입양`") == 1 { print "MD\t" $0 }
    index($0, "- `선행 착지`") == 1 { print "PL\t" $0 }
    index($0, "- `재킥오프`") == 1 { print "RK\t" $0 }
    index($0, "- `적용 프로브 코드`") == 1 { print "AC\t" $0 }
    index($0, "- `적용 점검`") == 1 { print "AK\t" $0 }
    index($0, "- `라벨 인정`") == 1 { print "LA\t" $0 }
    index($0, "- `플러그인 허용`") == 1 { print "PA\t" $0 }
    index($0, "- `계정 이전 허용`") == 1 { print "FA\t" $0 }
    index($0, "- `급한 런`") == 1 { print "UR\t" $0 }
    index($0, "- `수리 사건`") == 1 { print "RE\t" $0 }
    index($0, "- `리뷰 PR`") == 1 { print "VP\t" $0 }
    index($0, "- `리뷰 게시`") == 1 { print "VG\t" $0 }
    index($0, "- `리뷰 깊이`") == 1 { print "VD\t" $0 }
    index($0, "- `리뷰 문면`") == 1 { print "VF\t" $0 }
    index($0, "- `출처 티켓`") == 1 { print "ST\t" $0 }
    index($0, "- `강제 표면 승인`") == 1 { print "SA\t" $0 }
    index($0, "- `확인 스크립트`") == 1 { print "VS\t" $0 }
    END {
      if (kind) print "K\t1"
      print "N\t" n_auth
      print "H\t" hdr
      # Header fields: for each `[; ]key=` the LAST occurrence wins and the
      # value runs to the next `;` — the same reading the sed form gives.
      rest = hdr; pos = 0
      while (match(rest, /[; ][A-Za-z0-9_-]+=/)) {
        at = pos + RSTART
        key = substr(rest, RSTART + 1, RLENGTH - 2)
        last[key] = at + RLENGTH - 1
        pos += RSTART; rest = substr(rest, RSTART + 1)
      }
      for (key in last) {
        v = substr(hdr, last[key] + 1)
        q = index(v, ";"); if (q > 0) v = substr(v, 1, q - 1)
        sub(/[[:space:]]+$/, "", v)
        print "HF\t" key "\t" v
      }
    }
  ' "$MANIFEST" </dev/null)"
  MANIFEST_MEMO_PATH="$MANIFEST"
}

# ---------------------------------------------------------------------------
# The run directory's preprocessing cache, `<run-dir>/precache`. The gate turns
# it on (`PRECACHE_ON=1`); the driver never does, and without it nothing below
# reads or writes a file.
#
# WHAT IT HOLDS. The manifest bytes it was written from, the memo
# `manifest_snapshot_take` built from those bytes, the plan memo when the call
# that wrote it had built one, and — when `check_manifest` passed without a
# warning — the verdict of the checks that read nothing but the manifest and
# the files `PRECACHE_INPUTS` names, each recorded with the bytes it held.
#
# VALID BY BYTES, NEVER BY TIME. Each entry reads the manifest with a builtin
# and takes the memo only when the bytes equal the cached ones, and the verdict
# only when every input file still holds its recorded bytes. A change made in
# the same second, or one that puts the old modification time back, is seen
# all the same: nothing here asks the filesystem for a time.
#
# NOTHING GIT ANSWERS IS CACHED. The current directory's common git directory,
# a target worktree's existence and its `git rev-parse` are asked on every call
# in `check_manifest`, outside the cached stretches: the manifest bytes stay
# the same when the repositories move.
#
# THE FIRST LINE IS THE FORMAT AND THE SECOND THIS FILE'S DIRECTORY. A cache
# whose first two lines are not this code's is ignored and replaced. Records
# follow as `\x1e<key>\x1f<value>`; a value holding either separator is not
# written, and a file holding a NUL byte is not read.
#
# AT MOST ONE WRITE PER CALL, AND ONLY WHEN THE CACHE GAINS SOMETHING, to a
# temp file in the same directory renamed over the old one, so a reader sees a
# whole old cache or a whole new one. A missing or unwritable run directory
# skips the write and changes no verdict: the call builds what it needs.
# ---------------------------------------------------------------------------
PRECACHE_FORMAT='cc-precache 1'
PRECACHE_ON=0
# The files under this directory the cached checks read besides the manifest:
# the runner list of the pre-authorization matcher and the entry plan checker.
PRECACHE_INPUTS='rules/사전-인가-대조.sh prompts/entry-plan.check.jq'

precache_reset() {
  PRECACHE_FILE=""; PRECACHE_RID=""; PRECACHE_MBYTES=""; PRECACHE_MOK=0
  PRECACHE_HIT=0; PRECACHE_PLAN_HIT=0; PRECACHE_VERDICT=0; PRECACHE_VERDICT_NEW=0
  # The grant's records: `GC_*` as the cache holds them, `GN_*` as this call
  # read them. `PRECACHE_G_HIT` says the cached ones answer for this grant.
  PRECACHE_GC_PATH=""; PRECACHE_GC_RUN=""; PRECACHE_GC_BYTES=""
  PRECACHE_GC_BLOCK=""; PRECACHE_GC_OWNER=""; PRECACHE_G_HIT=0
  PRECACHE_GN_PATH=""; PRECACHE_GN_RUN=""; PRECACHE_GN_BYTES=""
  PRECACHE_GN_BLOCK=""; PRECACHE_GN_OWNER=""; PRECACHE_GN_HAVE_OWNER=0; PRECACHE_GN_HAVE_BLOCK=0
}
precache_reset

precache_bytes_into() {
  # precache_bytes_into <out-var> <file> — the file's whole bytes, read with a
  # builtin. rc 1 when it is not a readable regular file, when the read failed,
  # or when it holds a NUL byte (`read -d ''` answers 0 when it stops at a NUL
  # and 1 at the end of the file).
  local __pcb=""
  [ -f "$2" ] && [ -r "$2" ] || return 1
  if { IFS= read -r -d '' __pcb; } 2>/dev/null < "$2"; then return 1; fi
  [ -n "$__pcb" ] || [ ! -s "$2" ] || return 1
  printf -v "$1" '%s' "$__pcb"
}

precache_runid_into() {
  # precache_runid_into <out-var> <manifest bytes> — the header's `run-id=` read
  # from the bytes the way the memo reads it: lines 2 to 8 joined by spaces, the
  # last `[; ]run-id=`, up to the next `;`, trailing white space cut. Empty when
  # there is none. It only says where the cache is; the memo's own value is
  # compared before a write.
  local __pr_rest="$2" __pr_line __pr_hdr="" __pr_i=1 __pr_v=""
  while [ "$__pr_i" -le 8 ] && [ -n "$__pr_rest" ]; do
    __pr_line=${__pr_rest%%$'\n'*}
    case "$__pr_rest" in *$'\n'*) __pr_rest=${__pr_rest#*$'\n'} ;; *) __pr_rest="" ;; esac
    [ "$__pr_i" -lt 2 ] || __pr_hdr="$__pr_hdr$__pr_line "
    __pr_i=$((__pr_i + 1))
  done
  case "$__pr_hdr" in
    *[\;\ ]run-id=*)
      __pr_v=${__pr_hdr##*[; ]run-id=}
      __pr_v=${__pr_v%%;*}
      __pr_v="${__pr_v%"${__pr_v##*[![:space:]]}"}" ;;
  esac
  printf -v "$1" '%s' "$__pr_v"
}

precache_load() {
  # precache_load — fill the memo (and the plan memo, and the verdict flag) from
  # the run directory's cache when it was written from this manifest's bytes.
  # rc 1 leaves the memo to the caller; the bytes it read stay in
  # `PRECACHE_MBYTES` for the write.
  local c head rs=$'\x1e' us=$'\x1f' rec k v d f fb memo="" plan="" planok="" ver="" \
    inputs_ok=1 have_m=0 have_memo=0 gp="" gr="" gb="" gk="" go=""
  precache_bytes_into PRECACHE_MBYTES "$MANIFEST" </dev/null || return 1
  PRECACHE_MOK=1
  precache_runid_into PRECACHE_RID "$PRECACHE_MBYTES"
  [ -n "$PRECACHE_RID" ] || return 1
  rundir_of_run_id_into d "$PRECACHE_RID" || return 1
  PRECACHE_FILE="$d/precache"
  precache_bytes_into c "$PRECACHE_FILE" || return 1
  head="$PRECACHE_FORMAT"$'\n'"$ORCH_DIR"$'\n'
  case "$c" in "$head"*) c=${c#"$head"} ;; *) return 1 ;; esac
  while :; do
    case "$c" in "$rs"*) c=${c#"$rs"} ;; *) break ;; esac
    rec=${c%%"$rs"*}; c=${c#"$rec"}
    k=${rec%%"$us"*}; v=${rec#*"$us"}
    case "$k" in
      M) [ "$v" = "$PRECACHE_MBYTES" ] || return 1; have_m=1 ;;
      MEMO) memo=$v; have_memo=1 ;;
      PLANOK) planok=$v ;;
      PLAN) plan=$v ;;
      V) ver=$v ;;
      GP) gp=$v ;;
      GR) gr=$v ;;
      GB) gb=$v ;;
      GK) gk=$v ;;
      GO) go=$v ;;
      I:*)
        f=${k#I:}
        if ! precache_bytes_into fb "$ORCH_DIR/$f" || [ "$fb" != "$v" ]; then inputs_ok=0; fi ;;
    esac
  done
  [ -z "$c" ] && [ "$have_m" = 1 ] && [ "$have_memo" = 1 ] || return 1
  MANIFEST_MEMO=$memo
  PRECACHE_HIT=1
  if [ -n "$planok" ]; then
    MANIFEST_PLAN_MEMO_FOR="${MANIFEST_MEMO_GEN:-0}:$MANIFEST"
    MANIFEST_PLAN_MEMO=$plan; MANIFEST_PLAN_MEMO_OK=$planok
    PRECACHE_PLAN_HIT=1
  fi
  if [ "$ver" = 1 ] && [ "$inputs_ok" = 1 ]; then PRECACHE_VERDICT=1; fi
  PRECACHE_GC_PATH=$gp; PRECACHE_GC_RUN=$gr; PRECACHE_GC_BYTES=$gb
  PRECACHE_GC_BLOCK=$gk; PRECACHE_GC_OWNER=$go
  return 0
}

precache_grant_check() {
  # precache_grant_check — set `PRECACHE_G_HIT` when the cache holds the grant
  # at `GRANT`, for this run id, with the bytes the file holds now; otherwise
  # note those bytes as this call's, for the write. Called by the grant block's
  # reader before it cuts the block.
  local gb
  PRECACHE_G_HIT=0
  PRECACHE_GN_PATH=""; PRECACHE_GN_RUN=""; PRECACHE_GN_BYTES=""
  PRECACHE_GN_BLOCK=""; PRECACHE_GN_OWNER=""; PRECACHE_GN_HAVE_OWNER=0; PRECACHE_GN_HAVE_BLOCK=0
  [ "$PRECACHE_ON" = 1 ] && [ "$PRECACHE_MOK" = 1 ] && [ -n "${GRANT:-}" ] || return 0
  precache_bytes_into gb "$GRANT" || return 0
  if [ "$PRECACHE_HIT" = 1 ] && [ -n "$PRECACHE_GC_PATH" ] && [ "$PRECACHE_GC_PATH" = "$GRANT" ] \
     && [ "$PRECACHE_GC_RUN" = "${RUN_ID:-}" ] && [ "$PRECACHE_GC_BYTES" = "$gb" ]; then
    PRECACHE_G_HIT=1
    return 0
  fi
  PRECACHE_GN_PATH=$GRANT; PRECACHE_GN_RUN=${RUN_ID:-}; PRECACHE_GN_BYTES=$gb
}

precache_store() {
  # precache_store — write what this call built into the run directory's cache
  # when the cache did not already hold it. Never fails the caller.
  local d tmp out v f fb now_m rid g="" rs=$'\x1e' us=$'\x1f' plan_cur=0 grant_new=0
  [ "$PRECACHE_ON" = 1 ] && [ "$PRECACHE_MOK" = 1 ] && [ -n "$PRECACHE_FILE" ] || return 0
  manifest_memo_on || return 0
  [ "${MANIFEST_PLAN_MEMO_FOR:-}" != "${MANIFEST_MEMO_GEN:-0}:$MANIFEST" ] || plan_cur=1
  if [ -n "$PRECACHE_GN_PATH" ] && [ "$PRECACHE_GN_HAVE_BLOCK" = 1 ] \
     && [ "$PRECACHE_GN_HAVE_OWNER" = 1 ]; then
    grant_new=1
  fi
  if [ "$PRECACHE_HIT" = 1 ] && [ "$PRECACHE_VERDICT_NEW" = 0 ] && [ "$grant_new" = 0 ] \
     && { [ "$plan_cur" = 0 ] || [ "$PRECACHE_PLAN_HIT" = 1 ]; }; then
    return 0
  fi
  d=${PRECACHE_FILE%/*}
  [ -d "$d" ] && [ -w "$d" ] || return 0
  manifest_memo_one_into rid "HF	run-id	"
  [ "$rid" = "$PRECACHE_RID" ] || return 0
  # A memo this call built came from a read after the one kept in
  # `PRECACHE_MBYTES`, so the two are known to match only when the file still
  # holds those bytes.
  if [ "$PRECACHE_HIT" = 0 ]; then
    precache_bytes_into now_m "$MANIFEST" </dev/null && [ "$now_m" = "$PRECACHE_MBYTES" ] || return 0
  fi
  out="$PRECACHE_MBYTES$MANIFEST_MEMO"
  [ "$plan_cur" = 0 ] || out="$out${MANIFEST_PLAN_MEMO:-}"
  case "$out" in *"$rs"*|*"$us"*) return 0 ;; esac
  out="$PRECACHE_FORMAT"$'\n'"$ORCH_DIR"$'\n'"${rs}M${us}$PRECACHE_MBYTES${rs}MEMO${us}$MANIFEST_MEMO"
  if [ "$plan_cur" = 1 ]; then
    out="$out${rs}PLANOK${us}${MANIFEST_PLAN_MEMO_OK:-0}${rs}PLAN${us}${MANIFEST_PLAN_MEMO:-}"
  fi
  if [ "$PRECACHE_VERDICT_NEW" = 1 ] || [ "$PRECACHE_VERDICT" = 1 ]; then
    v="${rs}V${us}1"
    for f in $PRECACHE_INPUTS; do
      if precache_bytes_into fb "$ORCH_DIR/$f"; then
        case "$fb" in *"$rs"*|*"$us"*) v=""; break ;; esac
        v="$v${rs}I:$f${us}$fb"
      else
        v=""; break
      fi
    done
    out="$out$v"
  fi
  # The grant's records: the cached ones carried over when they answered this
  # call, or the ones this call read when the grant still holds those bytes.
  if [ "$PRECACHE_G_HIT" = 1 ]; then
    g="${rs}GP${us}$PRECACHE_GC_PATH${rs}GR${us}$PRECACHE_GC_RUN${rs}GB${us}$PRECACHE_GC_BYTES"
    g="$g${rs}GK${us}$PRECACHE_GC_BLOCK${rs}GO${us}$PRECACHE_GC_OWNER"
  elif [ "$grant_new" = 1 ] && precache_bytes_into fb "$PRECACHE_GN_PATH" \
       && [ "$fb" = "$PRECACHE_GN_BYTES" ]; then
    case "$PRECACHE_GN_PATH$PRECACHE_GN_RUN$PRECACHE_GN_BYTES$PRECACHE_GN_BLOCK$PRECACHE_GN_OWNER" in
      *"$rs"*|*"$us"*) ;;
      *)
        g="${rs}GP${us}$PRECACHE_GN_PATH${rs}GR${us}$PRECACHE_GN_RUN${rs}GB${us}$PRECACHE_GN_BYTES"
        g="$g${rs}GK${us}$PRECACHE_GN_BLOCK${rs}GO${us}$PRECACHE_GN_OWNER" ;;
    esac
  fi
  out="$out$g"
  tmp="$PRECACHE_FILE.tmp.$$"
  if printf '%s' "$out" 2>/dev/null > "$tmp"; then
    mv -f "$tmp" "$PRECACHE_FILE" 2>/dev/null || rm -f "$tmp" 2>/dev/null || :
  else
    rm -f "$tmp" 2>/dev/null || :
  fi
  return 0
}

manifest_memo_on() {
  [ -n "$MANIFEST_MEMO_PATH" ] && [ "$MANIFEST_MEMO_PATH" = "$MANIFEST" ]
}

manifest_memo_one() {
  # manifest_memo_one <prefix> — the rest of the first record line that starts
  # with `<prefix>`, printed with a newline; nothing when there is none.
  local pre="
$1" rest
  case "$MANIFEST_MEMO" in
    *"$pre"*) rest="${MANIFEST_MEMO#*"$pre"}"; printf '%s\n' "${rest%%
*}" ;;
  esac
}

manifest_memo_all() {
  # manifest_memo_all <prefix> — every record line starting with `<prefix>`,
  # in file order, one per line.
  local pre="
$1" rest="$MANIFEST_MEMO"
  while :; do
    case "$rest" in *"$pre"*) ;; *) break ;; esac
    rest="${rest#*"$pre"}"
    printf '%s\n' "${rest%%
*}"
  done
}

manifest_row_fields() {
  # manifest_row_fields <row> <key> [<terminate-last>] — the value of every
  # `<key>=` field of one `|`-delimited row, leading spaces and trailing
  # whitespace stripped, in order. The fork-free form of
  # `printf '%s' "$row" | tr '|' '\n' | sed -n "s/^ *key=//p" | sed 's/[[:space:]]*$//'`.
  #
  # THE ROW'S LAST FIELD HAS NO TRAILING NEWLINE in that form — `printf '%s'`
  # gives `tr` none to convert — and callers compare bytes, so the last field
  # is printed the same way here unless the third argument asks for a newline.
  local row="$1" key="$2" term="${3:-0}" part v n=0 i=0
  local oldifs="$IFS"
  IFS='|'
  set -f
  for part in $row; do n=$((n + 1)); done
  for part in $row; do
    i=$((i + 1))
    part="${part#"${part%%[! ]*}"}"
    case "$part" in
      "$key="*)
        v="${part#"$key="}"; v="${v%"${v##*[![:space:]]}"}"
        if [ "$i" = "$n" ] && [ "$term" != "1" ]; then printf '%s' "$v"; else printf '%s\n' "$v"; fi ;;
    esac
  done
  set +f
  IFS="$oldifs"
}

manifest_memo_all_into() {
  # manifest_memo_all_into <out-var> <prefix> — what `$(manifest_memo_all
  # <prefix>)` gives (the record lines joined by newlines, trailing newlines
  # cut), assigned to <out-var>.
  local __mma_pre="
$2" __mma_rest="$MANIFEST_MEMO" __mma_acc='' __mma_n=0
  while :; do
    case "$__mma_rest" in *"$__mma_pre"*) ;; *) break ;; esac
    __mma_rest="${__mma_rest#*"$__mma_pre"}"
    if [ "$__mma_n" = 1 ]; then __mma_acc="$__mma_acc
"; fi
    __mma_acc="$__mma_acc${__mma_rest%%
*}"
    __mma_n=1
  done
  while :; do
    case "$__mma_acc" in *"
") __mma_acc="${__mma_acc%
}" ;; *) break ;; esac
  done
  printf -v "$1" '%s' "$__mma_acc"
}

manifest_rows_into() {
  # manifest_rows_into <out-var> <memo-tag> <reader> — what `$(<reader>)` gives
  # for a row reader whose memo form is `manifest_memo_all "<memo-tag><TAB>"`,
  # assigned to <out-var>: from the memo with builtins only, else the reader.
  if manifest_memo_on; then manifest_memo_all_into "$1" "$2	"; return 0; fi
  printf -v "$1" '%s' "$("$3")"
}

lines_nonempty_count_into() {
  # lines_nonempty_count_into <out-var> <text> — the number of non-empty lines
  # of <text>, the count `printf '%s' <text> | grep -c .` gives for row text.
  local __lnc_l __lnc_n=0
  if [ -n "$2" ]; then
    while IFS= read -r __lnc_l; do
      [ -z "$__lnc_l" ] || __lnc_n=$((__lnc_n + 1))
    done <<< "$2"
  fi
  printf -v "$1" '%s' "$__lnc_n"
}

manifest_row_fields_into() {
  # manifest_row_fields_into <out-var> <row> <key> — what `$(manifest_row_fields
  # <row> <key>)` gives (every value joined by newlines, trailing newlines cut),
  # assigned to <out-var>.
  local __mrf_part __mrf_v __mrf_acc='' __mrf_n=0 __mrf_key="$3"
  local __mrf_oldifs="$IFS"
  IFS='|'
  set -f
  for __mrf_part in $2; do
    __mrf_part="${__mrf_part#"${__mrf_part%%[! ]*}"}"
    case "$__mrf_part" in
      "$__mrf_key="*)
        __mrf_v="${__mrf_part#"$__mrf_key="}"; __mrf_v="${__mrf_v%"${__mrf_v##*[![:space:]]}"}"
        if [ "$__mrf_n" = 1 ]; then __mrf_acc="$__mrf_acc
"; fi
        __mrf_acc="$__mrf_acc$__mrf_v"
        __mrf_n=1 ;;
    esac
  done
  set +f
  IFS="$__mrf_oldifs"
  while :; do
    case "$__mrf_acc" in *"
") __mrf_acc="${__mrf_acc%
}" ;; *) break ;; esac
  done
  printf -v "$1" '%s' "$__mrf_acc"
}

# Set only by `--replan`. Default 0 so the guard below refuses by default: the
# expensive mistake is re-planning a run that is already under way, and a
# default that permits it makes the refusal reachable only by remembering to
# ask for it.
REPLAN=0

# Set only by `--preflight`. The manifest's kickoff checks run and the process
# ends before the run directory, the ledger or the exit trap exist.
PREFLIGHT=0

# Every reader that hands "$MANIFEST" to awk, sed or grep as a file operand
# closes stdin on the same line with `</dev/null`. awk given an empty operand
# opens no file and reads stdin instead, so an empty MANIFEST under an open
# pipe would block or hash the pipe's bytes; with stdin closed it reads nothing
# and prints what it prints for an empty input. A non-empty MANIFEST reads the
# file alone, so output and exit status are unchanged. grep and sed never read
# stdin for an empty operand and carry the redirect only to keep one shape.
manifest_header() {
  # No trailing newline in either form: `tr` turns the last newline into a
  # space, and the memo's record already carries that space.
  local h
  if manifest_memo_on; then manifest_memo_one_into h "H	"; printf '%s' "$h"; return 0; fi
  sed -n '2,8p' "$MANIFEST" </dev/null | tr '\n' ' '
}

manifest_memo_one_into() {
  # manifest_memo_one_into <out-var> <prefix> — `manifest_memo_one` without its
  # newline, assigned to <out-var>; empty when there is no such record.
  local __mmo_pre="
$2" __mmo_rest=''
  case "$MANIFEST_MEMO" in
    *"$__mmo_pre"*) __mmo_rest="${MANIFEST_MEMO#*"$__mmo_pre"}"; __mmo_rest="${__mmo_rest%%
*}" ;;
  esac
  printf -v "$1" '%s' "$__mmo_rest"
}

manifest_hdr_field() {
  # No trailing newline either — the file form's `sed` inherits the missing
  # newline from `manifest_header`, and callers compare the bytes.
  local v
  if manifest_memo_on; then manifest_memo_one_into v "HF	$1	"; printf '%s' "$v"; return 0; fi
  manifest_header | sed -n "s/.*[; ]$1=\([^;]*\).*/\1/p" | sed 's/[[:space:]]*$//'
}

manifest_hdr_field_into() {
  # manifest_hdr_field_into <out-var> <key> — `manifest_hdr_field`, assigned to
  # <out-var>: from the memo with builtins only, else the file form.
  if manifest_memo_on; then manifest_memo_one_into "$1" "HF	$2	"; return 0; fi
  printf -v "$1" '%s' "$(manifest_hdr_field "$2")"
}

manifest_field_into() {
  # manifest_field_into <out-var> <section> <key> — `manifest_field` with the
  # trailing newline cut, assigned to <out-var>: from the memo with builtins
  # only, else the file form.
  if manifest_memo_on; then manifest_memo_one_into "$1" "F	$2	$3	"; return 0; fi
  printf -v "$1" '%s' "$(manifest_field "$2" "$3")"
}

manifest_field() {
  # manifest_field <section> <key> — CANON rendering inside one `## <section>`.
  if manifest_memo_on; then manifest_memo_one "F	$1	$2	"; return 0; fi
  awk -v want="## $1" -v key="$2" '
    $0 == want { inb=1; next }
    inb && /^## / { exit }
    inb { pat = "^\\*\\*" key "\\*\\*: "; if ($0 ~ pat) { sub(pat, "", $0); print; exit } }
  ' "$MANIFEST" </dev/null
}

manifest_plan_json() {
  # The kickoff freezes its step graph as ONE fenced JSON block under
  # `## 실행 계획`. The driver read none of it until the design arm needed a
  # single field; the extractor returns the whole block so the next field is a
  # jq path and not a second scanner. The memo carries the block's lines as `J`
  # records; without the memo the block is read from the file.
  if manifest_memo_on; then manifest_memo_all "J	"; return 0; fi
  awk '
    $0 == "## 실행 계획" { inb=1; next }
    inb && /^## / { exit }
    inb && !fence && /^```json/ { fence=1; next }
    inb && fence && /^```/ { exit }
    inb && fence { print }
  ' "$MANIFEST" </dev/null
}

manifest_plan_field() {
  # manifest_plan_field <jq-path> — the raw jq value (`true`/`false`/`null`/…).
  # `null` for an absent key and an empty string for an absent block, so the
  # caller compares against a literal rather than testing truthiness: jq's `//`
  # treats `false` as absent, which is the one value this reader must not lose.
  local v
  if manifest_plan_field_memo_into v "$1"; then printf '%s\n' "$v"; return 0; fi
  if manifest_memo_on; then
    local j
    manifest_memo_all_into j "J	"
    jq -r "$1" 2>/dev/null <<< "$j" || printf 'null'
    return 0
  fi
  manifest_plan_json | jq -r "$1" 2>/dev/null || printf 'null'
}

manifest_plan_field_into() {
  # manifest_plan_field_into <out-var> <jq-path> — what `$(manifest_plan_field
  # <jq-path>)` gives, assigned to <out-var>.
  manifest_plan_field_memo_into "$1" "$2" && return 0
  printf -v "$1" '%s' "$(manifest_plan_field "$2")"
}

# The plan block's top-level string, boolean and null members, parsed by one
# `jq` per manifest snapshot. Records are `E<TAB><key><TAB><value>` for a member
# whose `jq -r .<key>` output is that value on one line, and `X<TAB><key>` for
# a member it is not (a number, an array, an object, a string with a newline),
# which the reader leaves to `jq`. Three `Q` records carry what the manifest
# check asks of the step list: the number of `visual` steps, the number of
# `visual-publish` steps, and whether a `split` step is there. The memo is kept
# only when the block is one JSON object; anything else leaves every question
# to `jq`.
MANIFEST_PLAN_MEMO_FOR=""; MANIFEST_PLAN_MEMO=""; MANIFEST_PLAN_MEMO_OK=0
manifest_plan_memo_load() {
  local __pml_for __pml_j __pml_out
  manifest_memo_on || return 1
  __pml_for="${MANIFEST_MEMO_GEN:-0}:$MANIFEST"
  if [ "$__pml_for" != "$MANIFEST_PLAN_MEMO_FOR" ]; then
    MANIFEST_PLAN_MEMO_FOR="$__pml_for"; MANIFEST_PLAN_MEMO=""; MANIFEST_PLAN_MEMO_OK=0
    manifest_memo_all_into __pml_j "J	"
    __pml_out=$(jq -rs '
      if length == 1 and (.[0] | type) == "object" then
        "OK",
        (.[0] | "Q\tvisual\t" + ([.steps[]? | select(type == "object" and .skill == "visual")] | length | tostring)),
        (.[0] | "Q\tvisual-publish\t" + ([.steps[]? | select(type == "object" and .skill == "visual-publish")] | length | tostring)),
        (.[0] | "Q\tsplit\t" + ([.steps[]? | if type == "object" then .skill else . end] | index("split") != null | tostring)),
        (.[0] | to_entries[]
          | if (.key | test("^[A-Za-z_][A-Za-z0-9_]*$") | not) then empty
            elif ((.value | type) == "string" and (.value | test("\n") | not))
              or (.value | type) == "boolean" or (.value | type) == "null"
            then "E\t" + .key + "\t" + (if (.value | type) == "string" then .value else (.value | tojson) end)
            else "X\t" + .key end)
      else empty end' 2>/dev/null <<< "$__pml_j") || __pml_out=''
    case "$__pml_out" in
      OK|OK"
"*) MANIFEST_PLAN_MEMO="
$__pml_out
"; MANIFEST_PLAN_MEMO_OK=1 ;;
    esac
  fi
  [ "$MANIFEST_PLAN_MEMO_OK" = 1 ]
}

manifest_plan_q_into() {
  # manifest_plan_q_into <out-var> <name> — a `Q` record of the memo above;
  # non-zero when the memo does not hold one, and the caller asks `jq`.
  local __pq_v
  manifest_plan_memo_load || return 1
  case "$MANIFEST_PLAN_MEMO" in
    *"
Q	$2	"*) ;;
    *) return 1 ;;
  esac
  __pq_v="${MANIFEST_PLAN_MEMO#*"
Q	$2	"}"
  printf -v "$1" '%s' "${__pq_v%%
*}"
}

manifest_plan_field_memo_into() {
  # manifest_plan_field_memo_into <out-var> <jq-path> — the plan field from the
  # memo above when <jq-path> is a plain `.<key>` the memo answers; non-zero
  # otherwise, and the caller asks `jq`. An absent key reads `null`, as `jq`
  # prints it.
  local __pfm_k __pfm_v
  case "$2" in .[A-Za-z_]*) ;; *) return 1 ;; esac
  __pfm_k="${2#.}"
  case "$__pfm_k" in *[!A-Za-z0-9_]*) return 1 ;; esac
  manifest_plan_memo_load || return 1
  case "$MANIFEST_PLAN_MEMO" in
    *"
X	$__pfm_k
"*) return 1 ;;
    *"
E	${__pfm_k}	"*)
      __pfm_v="${MANIFEST_PLAN_MEMO#*"
E	${__pfm_k}	"}"
      __pfm_v="${__pfm_v%%
*}" ;;
    *) __pfm_v='null' ;;
  esac
  printf -v "$1" '%s' "$__pfm_v"
}

review_expand_norm() {
  # review_expand_norm [<field>…] — the review fields named by the arguments,
  # one rule for every reader: a value outside `요구`·`문서표현` is dropped, a
  # repeated one is kept once, and the order is `요구,문서표현` whatever order
  # they came in. Prints the comma-joined list, or nothing.
  local f has_req='' has_doc='' out=''
  for f in "$@"; do
    case "$f" in
      요구) has_req=1 ;;
      문서표현) has_doc=1 ;;
    esac
  done
  [ -n "$has_req" ] && out='요구'
  [ -n "$has_doc" ] && out="${out:+$out,}문서표현"
  printf '%s' "$out"
}

review_expand_norm_lines() {
  # review_expand_norm over the field words on stdin, one per line.
  local line
  local -a vals=()
  while IFS= read -r line; do
    [ -n "$line" ] && vals+=("$line")
  done
  review_expand_norm ${vals[@]+"${vals[@]}"}
}

review_expand_csv() {
  # The plan's `review_expand` as the comma-joined field list the review line
  # carries. A plan frozen before the key existed reads `null`, and `null`, a
  # non-array and an empty array all read as no field opened — the default
  # review.
  { manifest_plan_json | jq -r '.review_expand | if type == "array" then .[] | strings else empty end' 2>/dev/null || true; } \
    | review_expand_norm_lines
}

review_expand_flag() {
  # ` --expand <fields>` when the plan opens a review field, nothing otherwise
  # — the shape `review_slice_flag` takes, so the line reads the same either
  # way.
  local v
  v=$(review_expand_csv)
  [ -n "$v" ] || return 0
  printf ' --expand %s' "$v"
}

manifest_intent_line() {
  # The first non-empty line of the fenced text block under `## 의도` — the
  # task sentence the design stage receives as its second positional argument.
  awk '
    $0 == "## 의도" { inb=1; next }
    inb && /^## / { exit }
    inb && /^```/ { if (fence) exit; fence=1; next }
    inb && fence && NF { print; exit }
  ' "$MANIFEST" </dev/null
}

manifest_targets() {
  if manifest_memo_on; then manifest_memo_all "T	"; return 0; fi
  grep -E '^- `target`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_rule_lines() {
  if manifest_memo_on; then manifest_memo_all "R	"; return 0; fi
  grep -E '^\*\*[^*]+\*\*: (켬|끔)$' "$MANIFEST" </dev/null 2>/dev/null || true
}

decision_confirm_auto() {
  # 0 when the run's decision-collection confirmation mode is `자동`: the
  # `## 인가` line `**결정 수거 확정**: 자동`, exactly. An absent line or any
  # other value is `수동`, so a manifest frozen before the line existed keeps
  # waiting on a person. The value is `자동|수동` rather than `켬|끔` so that
  # `manifest_rule_lines` does not take it for a rule setting.
  [ "$(manifest_field '인가' '결정 수거 확정')" = '자동' ]
}

manifest_preauth_rows() {
  if manifest_memo_on; then manifest_memo_all "P	"; return 0; fi
  grep -E '^- `사전 인가`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_autoadopt_rows_anywhere() {
  if manifest_memo_on; then manifest_memo_all "AW	"; return 0; fi
  grep -E '^- `자동 채택`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_design_roster_rows_anywhere() {
  if manifest_memo_on; then manifest_memo_all "DR	"; return 0; fi
  grep -E '^- `설계 로스터`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_clause_rows_raw() {
  if manifest_memo_on; then manifest_memo_all "C	"; return 0; fi
  grep -E '^- `종료 절`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_base_publish_rows() {
  if manifest_memo_on; then manifest_memo_all "BP	"; return 0; fi
  grep -E '^- `베이스 발행`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_base_design_rows() {
  if manifest_memo_on; then manifest_memo_all "BD	"; return 0; fi
  grep -E '^- `베이스 설계`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_source_ticket_rows() {
  if manifest_memo_on; then manifest_memo_all "ST	"; return 0; fi
  grep -E '^- `출처 티켓`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_verify_script_rows() {
  # Every `확인 스크립트` row anywhere in the manifest, in order: a script the
  # kickoff wrote for a termination clause, the target it is copied into and
  # the sha256 its bytes had when a person saw them.
  if manifest_memo_on; then manifest_memo_all "VS	"; return 0; fi
  grep -E '^- `확인 스크립트`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_adoption_rows() {
  if manifest_memo_on; then manifest_memo_all "AD	"; return 0; fi
  grep -E '^- `세그먼트 입양`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_merge_adoption_rows() {
  # The kickoff's `머지 입양` rows: one pull request merged outside the run, its
  # merge commit and head as the kickoff read them, handed to this run for a
  # post-merge review. `manifest_adoption_rows` keeps returning `세그먼트 입양`
  # rows only; a reader that means "any adoption row" reads both.
  if manifest_memo_on; then manifest_memo_all "MD	"; return 0; fi
  grep -E '^- `머지 입양`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_surface_approval_rows() {
  # The kickoff's `강제 표면 승인` rows: one enforcement-surface path of an
  # adopted segment a person approved at kickoff, bound to the base entry and
  # the branch entry that were shown.
  if manifest_memo_on; then manifest_memo_all "SA	"; return 0; fi
  grep -E '^- `강제 표면 승인`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_review_pr_rows() {
  if manifest_memo_on; then manifest_memo_all "VP	"; return 0; fi
  grep -E '^- `리뷰 PR`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_review_post_rows() {
  if manifest_memo_on; then manifest_memo_all "VG	"; return 0; fi
  grep -E '^- `리뷰 게시`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_review_depth_rows() {
  if manifest_memo_on; then manifest_memo_all "VD	"; return 0; fi
  grep -E '^- `리뷰 깊이`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_review_format_rows() {
  if manifest_memo_on; then manifest_memo_all "VF	"; return 0; fi
  grep -E '^- `리뷰 문면`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_predecessor_landing_rows() {
  if manifest_memo_on; then manifest_memo_all "PL	"; return 0; fi
  grep -E '^- `선행 착지`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_rekick_rows() {
  if manifest_memo_on; then manifest_memo_all "RK	"; return 0; fi
  grep -E '^- `재킥오프`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_apply_code_rows() {
  if manifest_memo_on; then manifest_memo_all "AC	"; return 0; fi
  grep -E '^- `적용 프로브 코드`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_apply_check_rows() {
  if manifest_memo_on; then manifest_memo_all "AK	"; return 0; fi
  grep -E '^- `적용 점검`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_label_ack_rows() {
  if manifest_memo_on; then manifest_memo_all "LA	"; return 0; fi
  grep -E '^- `라벨 인정`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_label_ack_checks() {
  # manifest_label_ack_checks <alias> — the `체크` of every `라벨 인정` row whose
  # `대상` is <alias>, one per line, in file order. The one reader the gate and
  # the driver use: no check, label or repository name is written anywhere
  # else, so a target opts in by its manifest row and by nothing in this code.
  local row
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "$(manifest_row_fields "$row" '대상')" = "$1" ] || continue
    manifest_row_fields "$row" '체크' 1
  done <<EOF
$(manifest_label_ack_rows)
EOF
}

manifest_label_ack_label() {
  # manifest_label_ack_label <alias> <check> — the `라벨` of the row naming that
  # (target, check) pair; nothing when no row does. The pair is unique
  # (check_manifest), so the first match is the only one.
  local row
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "$(manifest_row_fields "$row" '대상')" = "$1" ] || continue
    [ "$(manifest_row_fields "$row" '체크')" = "$2" ] || continue
    manifest_row_fields "$row" '라벨' 1
    return 0
  done <<EOF
$(manifest_label_ack_rows)
EOF
}

label_ack_row_check() {
  # Every `라벨 인정` row: `대상` is a declared alias; `체크`·`라벨`·`사유` are
  # present, non-empty, carry no `|` and no surrounding whitespace; `체크` holds
  # no comma, because the slice field and the poller's `실패 체크` both join
  # check names with a comma and a space; and each (target, check) pair is
  # declared once.
  local row a k v key seen="" aliases
  aliases=" $(target_aliases | tr '\n' ' ') "
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    a=$(manifest_row_fields "$row" '대상')
    case "$aliases" in *" $a "*) [ -n "$a" ] ;; *) false ;; esac \
      || die "「라벨 인정」 행의 대상이 「## 대상」 별칭이 아닙니다: $row"
    for key in 체크 라벨 사유; do
      case "$row" in *"| $key="*|*"|$key="*) ;; *) die "「라벨 인정」 행에 「${key}」가 없습니다: $row" ;; esac
      v=$(manifest_row_fields "$row" "$key" 1)
      [ "$(printf '%s\n' "$v" | wc -l | tr -d ' ')" = 1 ] \
        || die "「라벨 인정」 행의 「${key}」가 둘 이상입니다: $row"
      [ -n "$v" ] || die "「라벨 인정」 행의 「${key}」가 비었습니다: $row"
      case "$row" in
        *"$key=$v |"*|*"$key=$v") ;;
        *) die "「라벨 인정」 행의 「${key}」 값 앞뒤에 공백이 있거나 「|」가 섞였습니다: $row" ;;
      esac
      case "$v" in [[:space:]]*|*[[:space:]]) die "「라벨 인정」 행의 「${key}」 값 앞뒤에 공백이 있습니다: $row" ;; esac
    done
    k=$(manifest_row_fields "$row" '체크' 1)
    case "$k" in *,*) die "「라벨 인정」 행의 체크 이름에 쉼표가 있습니다 — 쉼표가 든 체크는 선언할 수 없습니다: $k" ;; esac
    case "$seen" in
      *"
${a}	${k}
"*) die "「라벨 인정」 행의 (대상, 체크) 쌍이 둘 이상입니다: $a / $k" ;;
    esac
    seen="$seen
${a}	${k}
"
  done <<EOF
$(manifest_label_ack_rows)
EOF
  return 0
}

clause_binding_check() {
  # Every `종료 절` row's optional `근거 실행`, which may repeat — one field per
  # command shape the clause needs. Each value: two words or more, no tab or run
  # of spaces, equal to a `사전 인가` row's `형태` or starting with that shape's
  # words, and not a repeat of an earlier value on the same row. A manifest
  # without the field checks as before. The binding digest already freezes the
  # whole row.
  local row v vals seen n pr shape ok
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    case "$row" in *"| 근거 실행="*) ;; *) continue ;; esac
    vals=$(manifest_row_fields "$row" '근거 실행' 1)
    seen="
"
    while IFS= read -r v; do
      v="${v%"${v##*[! ]}"}"
      case "$v" in
        *'	'*|*'  '*|' '*|'') die "「종료 절」 행의 「근거 실행」이 비었거나 탭·연속 공백이 있습니다: $row" ;;
      esac
      case "$seen" in
        *"
$v
"*) die "「종료 절」 행의 「근거 실행」이 중복됩니다: $v" ;;
      esac
      seen="$seen$v
"
      n=$(printf '%s' "$v" | awk '{ print NF }')
      [ "$n" -ge 2 ] || die "「종료 절」 행의 「근거 실행」은 두 낱말 이상의 형태입니다: $v"
      ok=0
      while IFS= read -r pr; do
        [ -n "$pr" ] || continue
        shape=$(manifest_row_fields "$pr" '형태' 1 | sed -n 1p)
        shape=$(printf '%s' "$shape" | sed 's/[[:space:]]\{1,\}/ /g;s/ $//')
        [ -n "$shape" ] || continue
        case "$v" in "$shape"|"$shape "*) ok=1; break ;; esac
      done <<EOF
$(manifest_preauth_rows)
EOF
      [ "$ok" = 1 ] || die "「종료 절」 행의 「근거 실행」을 덮는 「사전 인가」 행의 형태가 없습니다: $v"
    done <<EOF
$vals
EOF
  done <<EOF
$(manifest_clause_rows_raw)
EOF
  return 0
}

# The text arm of the post-run reading, shared with the gate's
# `gate_clause_postrun_basis`: a `종료 절` row whose `문면` says the evidence is
# read from the run report or the morning report has its evidence only after the
# run ends. Prints the basis token, or nothing. It reads `문면` alone — the
# callers own the `근거 시점`, `근거 실행` and `근거 처분` arms, so a row that
# carries one of those fields is decided before this predicate is asked.
clause_postrun_text_basis() {
  local text
  text=$(manifest_row_fields "$1" '문면' 1 | sed -n 1p)
  case "$text" in
    *'런 보고서에서 읽'*)   printf '%s' '문면 런 보고서에서 읽' ;;
    *'아침 보고서에서 읽'*) printf '%s' '문면 아침 보고서에서 읽' ;;
  esac
  return 0
}

clause_raw_values() {
  # clause_raw_values <row> <key> — every `<key>=` value of one row as its bytes
  # stand, one per line, each behind a `v:` mark so an empty last value survives
  # a command substitution. Only the one space the row grammar puts before the
  # next `|` is taken off; `manifest_row_fields` trims every surrounding space,
  # which hides a value that begins or ends with one.
  local row="$1" key="$2" part n=0 i=0 oldifs="$IFS"
  IFS='|'
  set -f
  for part in $row; do n=$((n + 1)); done
  for part in $row; do
    i=$((i + 1))
    part="${part#"${part%%[! ]*}"}"
    case "$part" in
      "$key="*)
        part="${part#"$key="}"
        [ "$i" = "$n" ] || part="${part% }"
        printf 'v:%s\n' "$part" ;;
    esac
  done
  set +f
  IFS="$oldifs"
}

clause_ci_row_check() {
  # clause_ci_row_check <row> — a `근거 처분=CI 결과` row: exactly one `근거 대상`,
  # a declared alias whose target row has a `원격 슬러그`, and one `근거 체크` or
  # more, one field per check name as `gh pr checks` prints it. The binding
  # digest folds runs of spaces and the re-kickoff reads ` ← ` as an option mark,
  # so a name carrying either cannot be frozen; a comma can. A `|` inside a name
  # splits it, and the piece it leaves is no ` <키>=<값>` field.
  local row="$1" v al='' n=0 seen slug part i=0 oldifs="$IFS"
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    n=$((n + 1)); al="${v#v:}"
  done <<EOF
$(clause_raw_values "$row" '근거 대상')
EOF
  [ "$n" = 1 ] || die "「근거 처분=CI 결과」 행에는 「근거 대상」이 정확히 하나 있어야 합니다(관측 ${n}개): $row"
  case "$al" in ''|*[[:space:]]*) die "「종료 절」 행의 「근거 대상」이 비었거나 공백이 있습니다: $row" ;; esac
  case " $(target_aliases | tr '\n' ' ') " in
    *" $al "*) ;;
    *) die "「종료 절」 행의 「근거 대상」이 「## 대상」 별칭이 아닙니다: $al" ;;
  esac
  slug=$(target_field "$al" '원격 슬러그')
  case "$slug" in ''|'-'|'(없음)') die "「종료 절」 행의 「근거 대상」에 「원격 슬러그」가 없습니다: $al" ;; esac
  IFS='|'
  set -f
  for part in $row; do
    i=$((i + 1))
    [ "$i" -gt 1 ] || continue
    case "$part" in
      ' '[!\ =]*=*) ;;
      *) set +f; IFS="$oldifs"
         die "「근거 처분=CI 결과」 행에 「키=값」 꼴이 아닌 조각이 있습니다 — 체크 이름에 「|」를 쓸 수 없습니다: $row" ;;
    esac
  done
  set +f
  IFS="$oldifs"
  n=0
  seen="
"
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    n=$((n + 1)); v="${v#v:}"
    case "$v" in
      '') die "「종료 절」 행의 「근거 체크」가 비었습니다: $row" ;;
      [[:space:]]*|*[[:space:]]) die "「종료 절」 행의 「근거 체크」 값 앞뒤에 공백이 있습니다: $row" ;;
      *'  '*|*[[:cntrl:]]*) die "「종료 절」 행의 「근거 체크」에 탭·연속 공백·제어 문자가 있습니다: $row" ;;
      *' ← '*) die "「종료 절」 행의 「근거 체크」에 선택지 표지 「 ← 」가 있습니다: $row" ;;
    esac
    case "$seen" in
      *"
$v
"*) die "「종료 절」 행의 「근거 체크」가 중복됩니다: $v" ;;
    esac
    seen="$seen$v
"
  done <<EOF
$(clause_raw_values "$row" '근거 체크')
EOF
  [ "$n" -ge 1 ] || die "「근거 처분=CI 결과」 행에는 「근거 체크」가 하나 이상 있어야 합니다: $row"
  return 0
}

clause_scope_check() {
  # clause_scope_check <row> — the optional `변경 범위`: at most one, on a row with
  # exactly one `근거 실행`, and not on the section-selector shape, whose scope the
  # selector decides. Its value is git pathspecs split by single spaces; the gate
  # passes each word behind `:(glob)`, so a word that is an option, an absolute
  # path, its own pathspec magic or a climb out of the tree is refused.
  local row="$1" vals v w n=0 shape
  local -a ws=()
  vals=$(clause_raw_values "$row" '변경 범위')
  [ -n "$vals" ] || return 0
  [ "$(printf '%s\n' "$vals" | wc -l | tr -d ' ')" = 1 ] || die "「종료 절」 행의 「변경 범위」가 둘 이상입니다: $row"
  shape=$(manifest_row_fields "$row" '근거 실행' 1)
  [ -z "$shape" ] || n=$(printf '%s\n' "$shape" | wc -l | tr -d ' ')
  [ "$n" = 1 ] || die "「변경 범위」는 「근거 실행」이 정확히 하나인 「종료 절」 행에만 둡니다(관측 ${n}개): $row"
  case "$shape" in
    'bash scripts/test-gate.sh --sections'|'bash scripts/test-gate.sh --sections '*)
      die "「근거 실행=bash scripts/test-gate.sh --sections」 행에는 「변경 범위」를 둘 수 없습니다 — 범위는 절 선택기가 정합니다: $row" ;;
  esac
  v="${vals#v:}"
  case "$v" in
    ''|' '*|*' '|*'  '*|*[[:cntrl:]]*) die "「종료 절」 행의 「변경 범위」가 비었거나 앞뒤 공백·탭·연속 공백·제어 문자가 있습니다: $row" ;;
  esac
  read -r -a ws <<<"$v"
  for w in "${ws[@]}"; do
    case "$w" in
      -*|/*|:*) die "「종료 절」 행의 「변경 범위」 낱말은 「-」·「/」·「:」로 시작할 수 없습니다: $w" ;;
    esac
    case "/$w/" in */../*) die "「종료 절」 행의 「변경 범위」에 「..」 경로 조각이 있습니다: $w" ;; esac
  done
  return 0
}

# Every `종료 절` row carries exactly one disposition: `근거 실행` (one or more),
# `근거 시점=종단 뒤`, or `근거 처분=` with `사람 확인`, `런 안 사실` or `CI 결과`.
# A row with no field counts as `종단 뒤` only when `clause_postrun_text_basis`
# reads its `문면` that way, because the gate already settles such a row after
# the run. Which disposition a clause should have is kickoff's judgment; this
# check only refuses a row that has none or mixes two kinds, and a `근거 대상`,
# `근거 체크` or `변경 범위` that its row's disposition does not take.
#
# THIS IS NOT PART OF `check_manifest`. The gate re-enters `check_manifest` on
# every act, and a run frozen before dispositions were required would then stop
# at every act after a plugin update. The refusal belongs before the freeze: the
# kickoff's pre-write check, the re-kickoff draft check, the scripts that render
# a manifest, and the driver's start path for a run that has not started yet.
clause_disposition_check() {
  local row disp kinds k
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    kinds=0
    k=''
    case "$row" in *"| 근거 실행="*) kinds=$((kinds + 1)) ;; esac
    case "$row" in *"| 근거 시점="*) kinds=$((kinds + 1)) ;; esac
    case "$row" in
      *"| 근거 처분="*)
        kinds=$((kinds + 1))
        disp=$(manifest_row_fields "$row" '근거 처분' 1)
        [ "$(printf '%s\n' "$disp" | wc -l | tr -d ' ')" = 1 ] \
          || die "「종료 절」 행의 「근거 처분」이 둘 이상입니다: $row"
        k="${disp%"${disp##*[! ]}"}"
        case "$k" in
          '사람 확인'|'런 안 사실'|'CI 결과') ;;
          *) die "「종료 절」 행의 「근거 처분」 값은 「사람 확인」·「런 안 사실」·「CI 결과」 가운데 하나입니다: ${k:-(빈 값)}" ;;
        esac ;;
    esac
    [ "$kinds" -le 1 ] \
      || die "「종료 절」 행이 처분 두 종류(근거 실행·근거 시점·근거 처분)를 섞었습니다 — 한 종류만 둡니다: $row"
    if [ "$kinds" = 0 ] && [ -z "$(clause_postrun_text_basis "$row")" ]; then
      die "「종료 절」 행에 처분이 없습니다 — 근거 실행·근거 시점=종단 뒤·근거 처분=사람 확인|런 안 사실|CI 결과 가운데 하나를 둡니다: $row"
    fi
    if [ "$k" = 'CI 결과' ]; then
      clause_ci_row_check "$row"
    elif [ -n "$(clause_raw_values "$row" '근거 대상')$(clause_raw_values "$row" '근거 체크')" ]; then
      die "「근거 대상」·「근거 체크」는 「근거 처분=CI 결과」 행에만 둡니다: $row"
    fi
    clause_scope_check "$row"
  done <<EOF
$(manifest_clause_rows_raw)
EOF
  return 0
}

# Whether the driver's start path checks dispositions. `--preflight` always does,
# and so does a `--manifest` start that names no `--run-id` and whose ledger
# holds no row of a started run yet. A run that already started — resumed with
# `--run-id`, or one whose ledger carries such a row — is not stopped: it may
# already have acted, and its manifest was frozen under the rule of its own day.
#
# Neither the file nor the gate's `run` row says the run started. On a deferred
# start the fleet writes a stub ledger at this same path and then takes one
# `gate.sh snapshot`, which opens the run and appends its own `run` row
# (`교대=` before `run-id=`), both before it calls `run.sh --manifest`. What
# says it is a row only a walk writes: the driver's own `run` row, whose first
# field is `run-id=` (`main_loop_body`), or a `segment`, `교대 기동`,
# `stage-lease` or `stage-result` row, which a run routed through the gate
# leaves. A manifest whose ledger path cannot be derived is not checked here,
# as before.
clause_disposition_due() {   # clause_disposition_due <preflight 0|1> <cli run id>
  [ "$1" = 1 ] && return 0
  [ -n "$2" ] && return 1
  (
    derive_paths_from_manifest >/dev/null 2>&1 && [ -n "$LEDGER" ] || exit 1
    [ -f "$LEDGER" ] || exit 0
    ! grep -qE "^- \`(run\` \| run-id=${RUN_ID}( \||\$)|(segment|교대 기동|stage-lease|stage-result)\` \|)" "$LEDGER" 2>/dev/null
  )
}

clause_postrun_check() {
  # Every `종료 절` row's optional `근거 시점`: at most one, its value exactly
  # `종단 뒤`, and never beside `근거 실행` on the same row — a clause whose
  # evidence exists only after the run ends has no execution to run during it.
  # A manifest without the field checks as before. The binding digest already
  # freezes the whole row.
  local row v
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    case "$row" in *"| 근거 시점="*) ;; *) continue ;; esac
    v=$(manifest_row_fields "$row" '근거 시점' 1)
    [ "$(printf '%s\n' "$v" | wc -l | tr -d ' ')" = 1 ] \
      || die "「종료 절」 행의 「근거 시점」이 둘 이상입니다: $row"
    v="${v%"${v##*[! ]}"}"
    [ "$v" = "종단 뒤" ] \
      || die "「종료 절」 행의 「근거 시점」 값은 「종단 뒤」 하나입니다: ${v:-(빈 값)}"
    case "$row" in
      *"| 근거 실행="*) die "「종료 절」 행에 「근거 시점」과 「근거 실행」을 함께 둘 수 없습니다: $row" ;;
    esac
  done <<EOF
$(manifest_clause_rows_raw)
EOF
  return 0
}

# The interpreter options that take the program as a code string. A new-form
# `사전 인가` row whose shape ends in one opens every program the act can spell,
# so the writers refuse it. One list, read by both writers.
PREAUTH_CODE_STRING_OPTS='-c -e -E --eval -p --print -r --command'
# The runners the pre-authorization matcher treats as interpreters. A shape of
# any other runner reaches `형태=완전` only past its first non-option operand.
PREAUTH_INTERPRETERS='bash sh zsh python3 node'
# The two closed vocabularies of a new-form row.
PREAUTH_ROW_SURFACES='읽기 워크트리쓰기 트리밖쓰기 외부상태변경'
PREAUTH_ROW_REACHES='dev prod 배포트리거 기기전역'
# The reserved `짝 정리=` value of a machine-global row: the gate spells it out
# as this run's device cleanup for the dispatch that opened the act.
PREAUTH_DEVICE_PAIR='기기 정리'

preauth_row_refusal() {
  # preauth_row_refusal <row> — print why a `사전 인가` row is refused and
  # return 1; return 0 and print nothing for a row it accepts. <row> is the
  # manifest line or the bare `형태=… | … | 사유=…` value a kickoff source holds.
  #
  # A row with `표면=` and `도달=` is new-form; a row with neither and no
  # `짝 정리=` is old-form and passes untouched, as the defaults file's rows do.
  # A row with only one of the two, or `짝 정리=` alone, is refused. A new-form
  # row is refused for a value outside the two vocabularies, a tab or a run of
  # spaces in `형태=` or `짝 정리=` (the binding digest folds spaces, so two rows
  # differing only there would freeze one digest for two argvs), a shape ending
  # in an interpreter's code-string option, a shape of a non-interpreter runner
  # that does not reach past its first non-option operand (the matcher can never
  # call it complete, so the row would freeze with no effect), and a `짝 정리=`
  # that is not one shell-free argv of at most 200 bytes whose words containing
  # `/` are absolute paths.
  local row="$1" f k v shape="" surf="" reach="" pair="" has_s=0 has_r=0 has_p=0
  local first last nwords pos runners
  while IFS= read -r f; do
    f="${f#"${f%%[! ]*}"}"
    case "$f" in *=*) ;; *) continue ;; esac
    k="${f%%=*}"; v="${f#*=}"
    v="${v%"${v##*[! 	]}"}"
    case "$k" in
      형태)       shape="$v" ;;
      표면)       has_s=1; surf="$v" ;;
      도달)       has_r=1; reach="$v" ;;
      '짝 정리')  has_p=1; pair="$v" ;;
    esac
  done <<EOF
$(printf '%s' "$row" | tr '|' '\n')
EOF
  if [ "$has_s" = "0" ] && [ "$has_r" = "0" ]; then
    [ "$has_p" = "0" ] && return 0
    printf '짝 정리= 는 표면=·도달= 을 함께 적은 새 형식 행에만 둡니다'
    return 1
  fi
  if [ "$has_s" != "$has_r" ]; then
    printf '표면= 과 도달= 은 함께 적습니다 — 하나만 적은 행은 새 형식도 옛 형식도 아닙니다'
    return 1
  fi
  case " $PREAUTH_ROW_SURFACES " in *" $surf "*) [ -n "$surf" ] ;; *) false ;; esac \
    || { printf '표면 값이 어휘 밖입니다: %s — 허용: %s' "$surf" "$PREAUTH_ROW_SURFACES"; return 1; }
  case " $PREAUTH_ROW_REACHES " in *" $reach "*) [ -n "$reach" ] ;; *) false ;; esac \
    || { printf '도달 값이 어휘 밖입니다: %s — 허용: %s' "$reach" "$PREAUTH_ROW_REACHES"; return 1; }
  if [ "$reach" = "기기전역" ] && [ "$surf" != "트리밖쓰기" ]; then
    printf '도달=기기전역 행은 표면=트리밖쓰기 일 때만 받습니다: 표면=%s' "$surf"
    return 1
  fi
  [ -n "$shape" ] || { printf '새 형식 행에 형태= 가 없습니다'; return 1; }
  case "$shape" in
    *'	'*|*'  '*|' '*) printf '형태= 값에 탭이나 연속 공백이 있습니다'; return 1 ;;
  esac
  last="${shape##* }"
  case " $PREAUTH_CODE_STRING_OPTS " in
    *" $last "*) printf '형태의 마지막 낱말이 인터프리터의 코드 문자열 선택지(%s)입니다 — 그 행은 어떤 프로그램이든 엽니다' "$last"; return 1 ;;
  esac
  first="${shape%% *}"
  runners=$(awk -F'"' '/^runners="/ { print $2; exit }' "$ORCH_DIR/rules/사전-인가-대조.sh" 2>/dev/null)
  [ -n "$(printf '%s' "$runners" | tr -d ' ')" ] \
    || { printf '사전 인가 대조기에서 러너 목록을 읽지 못해 형태를 판정할 수 없습니다'; return 1; }
  case " $runners " in
    *" $first "*)
      case " $PREAUTH_INTERPRETERS " in
        *" $first "*) ;;
        *)
          nwords=$(printf '%s' "$shape" | awk '{ print NF }')
          pos=$(printf '%s' "$shape" | awk '{ for (i = 2; i <= NF; i++) { if ($i ~ /^-/) continue; print i; exit } }')
          [ -n "$pos" ] || pos=2
          if [ "$nwords" -le "$pos" ]; then
            printf '러너 %s 의 형태가 첫 비옵션 피연산자 자리 너머까지 닿지 않습니다 — 대조기가 이 행을 완전 일치로 볼 수 없어 행 값도 짝 정리도 효력이 없습니다' "$first"
            return 1
          fi ;;
      esac ;;
  esac
  # THE RESERVED VALUE IS RECOGNISED BEFORE THE ONE-ARGV CHECKS: it is not an
  # argv but a word the gate spells out, and only a machine-global row has a
  # device cleanup to spell.
  if [ "$has_p" = "1" ] && [ "$pair" = "$PREAUTH_DEVICE_PAIR" ]; then
    [ "$reach" = "기기전역" ] || {
      printf '짝 정리=%s 는 도달=기기전역 행에서만 받습니다: 도달=%s' "$PREAUTH_DEVICE_PAIR" "$reach"
      return 1
    }
  elif [ "$has_p" = "1" ]; then
    # A machine-global row opens its act through the machine-global cell,
    # which carries a cleanup ordinal only for the reserved value: a plain
    # argv here would be accepted and then never run, so it is refused.
    if [ "$reach" = "기기전역" ]; then
      printf '도달=기기전역 행의 짝 정리= 는 예약 값 %s 만 받습니다 — 그 밖의 정리 명령은 게이트가 열지 않습니다: 짝 정리=%s' "$PREAUTH_DEVICE_PAIR" "$pair"
      return 1
    fi
    [ -n "$pair" ] || { printf '짝 정리= 가 비었습니다'; return 1; }
    case "$pair" in
      *'	'*|*'  '*|' '*) printf '짝 정리= 값에 탭이나 연속 공백이 있습니다'; return 1 ;;
      *[\;\&\$\'\"\`\<\>]*) printf '짝 정리= 에 셸 메타문자가 있습니다 — 게이트는 셸 없이 낱말 그대로 실행합니다'; return 1 ;;
    esac
    [ "$(printf '%s' "$pair" | wc -c | tr -d ' ')" -le 200 ] \
      || { printf '짝 정리= 가 200 바이트를 넘습니다'; return 1; }
    f=$(printf '%s' "$pair" | awk '{ for (i = 1; i <= NF; i++) if (index($i, "/") > 0 && substr($i, 1, 1) != "/") { print $i; exit } }')
    [ -z "$f" ] || { printf '짝 정리= 의 경로 낱말이 절대 경로가 아닙니다: %s' "$f"; return 1; }
  fi
  return 0
}

preauth_pair_key() {
  # preauth_pair_key <row> — `<shape>\t<표면>/<도달>/<짝 정리>` of a new-form
  # row, nothing for any other row: two new-form rows naming one shape must
  # carry the same three values.
  local row="$1" f k v shape="" surf="" reach="" pair=""
  while IFS= read -r f; do
    f="${f#"${f%%[! ]*}"}"
    case "$f" in *=*) ;; *) continue ;; esac
    k="${f%%=*}"; v="${f#*=}"
    v="${v%"${v##*[! 	]}"}"
    case "$k" in
      형태) shape="$v" ;; 표면) surf="$v" ;; 도달) reach="$v" ;; '짝 정리') pair="$v" ;;
    esac
  done <<EOF
$(printf '%s' "$row" | tr '|' '\n')
EOF
  [ -n "$shape" ] && [ -n "$surf" ] && [ -n "$reach" ] || return 0
  printf '%s\t%s/%s/%s' "$shape" "$surf" "$reach" "$pair"
}

preauth_row_check() {
  # Every `사전 인가` row through `preauth_row_refusal`, and no shape named by
  # two new-form rows with different 표면, 도달 or 짝 정리. Old-form rows and
  # rows without a shape (the interview record) pass as they are.
  local row why key seen="" s
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    why=$(preauth_row_refusal "$row") || die "「사전 인가」 행이 거절됩니다 — $why: $row"
    key=$(preauth_pair_key "$row")
    [ -n "$key" ] || continue
    s="${key%%	*}"
    case "$seen" in
      *"
${s}	"*)
        case "$seen" in
          *"
${key}
"*) ;;
          *) die "「사전 인가」 행 둘이 같은 형태에 다른 표면·도달·짝 정리를 적었습니다: $s" ;;
        esac ;;
    esac
    seen="$seen
${key}
"
  done <<EOF
$(manifest_preauth_rows)
EOF
  return 0
}

# A copy of the pre-authorization rule's `closed_flags_only`: its body, from the
# line after the name to the closing brace, is byte-identical to the rule's, and
# a test cuts both and compares them. It assigns `i` and `w` without `local`,
# because the rule file is plain sh; its caller here declares them local.
run_closed_flags_only() {   # $1 interpreter, $2 shape, $3 script position: every word before it is a flag that changes no program source
  i=0; set -f
  for w in $2; do
    i=$((i + 1))
    { [ "$i" -ge 2 ] && [ "$i" -lt "$3" ]; } || continue
    case "$1:$w" in
      bash:-?*|sh:-?*|zsh:-?*) case "${w#-}" in *[!euvx]*) set +f; return 1 ;; esac ;;
      python3:-?*) case "${w#-}" in *[!uBEIsSO]*) set +f; return 1 ;; esac ;;
      *) set +f; return 1 ;;
    esac
  done
  set +f; return 0
}

manifest_prep_runner_form() {
  # manifest_prep_runner_form <shape> — 0 when the pre-authorization matcher
  # would read the shape as a runner form, which no row opens whole. The
  # runner list is read from the matcher itself. The script position is the
  # first non-option word (2 when none); an interpreter form is complete only
  # when that word is a script word and every word before it is a closed flag;
  # any other runner is complete once it has more words than that position.
  # Exit 2 when the runner list cannot be read.
  local first nwords pos w2 runners i w
  runners=$(awk -F'"' '/^runners="/ { print $2; exit }' "$ORCH_DIR/rules/사전-인가-대조.sh" 2>/dev/null)
  [ -n "$(printf '%s' "$runners" | tr -d ' ')" ] || return 2
  first=${1%% *}
  case " $runners " in *" $first "*) ;; *) return 1 ;; esac
  nwords=$(printf '%s' "$1" | awk '{ print NF }')
  pos=$(printf '%s' "$1" | awk '{ for (i = 2; i <= NF; i++) { if ($i ~ /^-/) continue; print i; exit } }')
  [ -n "$pos" ] || pos=2
  case " $PREAUTH_INTERPRETERS " in *" $first "*)
    w2=$(printf '%s' "$1" | awk -v p="$pos" '{ print $p }')
    case "$w2" in ''|-*|+*|/dev/stdin|/dev/fd/*|/proc/*/fd/*|'<('*) return 0 ;; esac
    run_closed_flags_only "$first" "$1" "$pos" && return 1
    return 0 ;;
  esac
  [ "$nwords" -gt "$pos" ] && return 1
  return 0
}

manifest_prep_reason() {
  # manifest_prep_reason <value> — print why a target's `실행 준비` value is
  # refused and return 1; return 0 for one the gate can run and open. The
  # value is taken from the raw row, from after `실행 준비=` to the next ` | `.
  local v="$1" first rest w row shape hit=0 rf
  v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
  [ -n "$v" ] || { printf '값이 비었습니다'; return 1; }
  case "$v" in
    *'|'*) printf "'|' 가 있습니다: %s" "$v"; return 1 ;;
    *'`'*) printf '백틱이 있습니다: %s' "$v"; return 1 ;;
    *'	'*|*'  '*) printf '탭이나 연속 공백이 있습니다 — 게이트는 공백으로 낱말을 나눕니다: %s' "$v"; return 1 ;;
  esac
  if printf '%s' "$v" | LC_ALL=C grep -q '[[:cntrl:]]'; then
    printf '제어 문자가 있습니다'; return 1
  fi
  first=${v%% *}
  case "$first" in
    */*) printf '첫 낱말 %s 에 빗금이 있습니다 — 프로그램은 PATH 의 이름으로 부릅니다' "$first"; return 1 ;;
  esac
  case "$v" in *' '*) rest=${v#* } ;; *) rest='' ;; esac
  for w in $rest; do
    case "$w" in
      -*=*) printf "낱말 %s 가 '=' 로 값을 붙인 선택지입니다 — 값을 공백으로 떼어 씁니다" "$w"; return 1 ;;
    esac
  done
  rf=0; manifest_prep_runner_form "$v" || rf=$?
  case "$rf" in
    0) printf '사전 인가 대조기가 러너 형태로 읽어 어떤 행도 이 명령을 완전 일치로 열지 못합니다: %s' "$v"; return 1 ;;
    2) printf '사전 인가 대조기에서 러너 목록을 읽지 못해 형태를 판정할 수 없습니다'; return 1 ;;
  esac
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    shape=$(manifest_row_fields "$row" '형태' 1 | sed -n '1p')
    [ "$shape" = "$v" ] && { hit=1; break; }
  done <<EOF
$(manifest_preauth_rows)
EOF
  [ "$hit" = "1" ] || { printf "형태=%s 인 「사전 인가」 행이 없습니다 — 그 행이 있어야 게이트가 준비 명령을 엽니다" "$v"; return 1; }
  return 0
}

manifest_copy_element_reason() {
  # manifest_copy_element_reason <element> — print why one `실행 복사` element
  # is refused and return 1; return 0 for a relative path the gate can copy.
  local e="$1" seg
  [ -n "$e" ] || { printf '빈 원소가 있습니다'; return 1; }
  case "$e" in
    /*) printf '절대 경로입니다: %s — 메인 워크트리 기준 상대 경로로 씁니다' "$e"; return 1 ;;
    *'|'*|*'`'*|*,*) printf "'|'·백틱·쉼표가 있습니다: %s" "$e"; return 1 ;;
  esac
  if printf '%s' "$e" | LC_ALL=C grep -q '[[:cntrl:]]'; then
    printf '제어 문자가 있습니다: %s' "$e"; return 1
  fi
  [ "$(printf '%s' "$e" | wc -c | tr -d ' ')" -le 240 ] || { printf '240 바이트를 넘습니다: %s' "$e"; return 1; }
  local IFS_SAVE="$IFS"; IFS='/'
  for seg in $e; do
    if [ "$seg" = ".." ]; then
      IFS="$IFS_SAVE"; printf "'..' 낱말이 있습니다: %s" "$e"; return 1
    fi
  done
  IFS="$IFS_SAVE"
  return 0
}

# THE VERIFICATION SCRIPT ROWS. A termination clause whose check is not in the
# repository is bound to a script the kickoff wrote under the target's main
# worktree, untracked, listed in the target's `실행 복사`, with one
# `- \`확인 스크립트\` | 대상=<별칭> | 경로=<상대 경로> | sha256=<64 hex>` row per
# file. The hash is the bytes a person saw at kickoff; clause-exec and both
# apply executors refuse a copy whose bytes differ. Paths are compared with a
# leading `./` taken off on both sides.
verify_script_pairs() {
  # verify_script_pairs <alias> — `<path><TAB><sha256>` for every `확인 스크립트`
  # row of that target, the path without a leading `./`, in manifest order.
  local row a p h
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    a=$(manifest_row_fields "$row" '대상' 1 | sed -n '1p')
    [ "$a" = "$1" ] || continue
    p=$(manifest_row_fields "$row" '경로' 1 | sed -n '1p'); p=${p#./}
    h=$(manifest_row_fields "$row" 'sha256' 1 | sed -n '1p')
    printf '%s\t%s\n' "$p" "$h"
  done <<EOF
$(manifest_verify_script_rows)
EOF
}

verify_script_observed() {
  # verify_script_observed <file> — the sha256 of a regular file that is not a
  # link, or `없음` for anything else.
  if [ -f "$1" ] && [ ! -L "$1" ]; then
    shasum -a 256 <"$1" 2>/dev/null | cut -d' ' -f1
  else
    printf '없음'
  fi
}

verify_script_tree_mismatch() {
  # verify_script_tree_mismatch <alias> <tree> — 0 when every `확인 스크립트`
  # file of the target is, under <tree>, a regular file whose sha256 is the
  # row's; otherwise 1 and `<path><TAB><expected><TAB><observed>` for the first
  # one that is not (`없음` when there is no such file).
  local p h o
  while IFS=$'\t' read -r p h; do
    [ -n "$p" ] || continue
    o=$(verify_script_observed "${2%/}/$p")
    [ "$o" = "$h" ] || { printf '%s\t%s\t%s\n' "$p" "$h" "${o:-없음}"; return 1; }
  done <<EOF
$(verify_script_pairs "$1")
EOF
  return 0
}

gate_clause_exec_copy_one() {
  # gate_clause_exec_copy_one <main worktree> <tree> <fixed commit> <relative
  # path> — copy one declared file from the main worktree to the same relative
  # path of the execution tree. 0 when copied; 1 with a warning naming the path
  # (never the content) otherwise. The source is a regular file, not a link,
  # under the main worktree by its text and by its physical path; the fixed
  # commit does not track the path; every parent of the destination inside the
  # tree is a directory that is not a link, or does not exist yet, so the copy
  # lands inside the tree; and nothing is at the destination yet.
  #
  # Defined here and not in gate.sh because the driver's S9 apply copies the
  # verification scripts through it too, and the gate sources this file.
  local root="${1%/}" t="${2%/}" f="$3" rel="$4" src dst rp sp d ls part acc=''
  local -a parts=()
  src="$root/$rel"; dst="$t/$rel"
  if [ ! -f "$src" ] || [ -L "$src" ]; then
    warn "clause-exec 복사: $rel — 메인 워크트리의 원본이 링크가 아닌 일반 파일이 아닙니다"; return 1
  fi
  rp=$(cd -P -- "$root" 2>/dev/null && pwd -P) || rp=''
  sp=$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P) || sp=''
  case "$sp/" in
    "${rp%/}/"*) ;;
    *) warn "clause-exec 복사: $rel — 원본의 물리 경로가 메인 워크트리 밖입니다"; return 1 ;;
  esac
  ls=$( (cd "$t" 2>/dev/null && git ls-tree "$f" -- "$rel" 2>/dev/null) || printf 'x')
  if [ -n "$ls" ]; then
    warn "clause-exec 복사: $rel — 고정 커밋이 추적하는 경로라 복사하지 않습니다"; return 1
  fi
  d=$(dirname -- "$rel")
  if [ "$d" != "." ]; then
    IFS='/' read -r -a parts <<<"$d"
    for part in "${parts[@]}"; do
      [ -n "$part" ] || continue
      acc="${acc:+$acc/}$part"
      if [ -L "$t/$acc" ] || { [ -e "$t/$acc" ] && [ ! -d "$t/$acc" ]; }; then
        warn "clause-exec 복사: $rel — 도착 경로의 상위 $acc 가 링크이거나 디렉터리가 아닙니다"; return 1
      fi
    done
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    warn "clause-exec 복사: $rel — 실행 트리에 그 경로가 이미 있습니다"; return 1
  fi
  if ! { mkdir -p -- "$(dirname -- "$dst")" 2>/dev/null && cp -p -- "$src" "$dst" 2>/dev/null; }; then
    warn "clause-exec 복사: $rel — 복사하지 못했습니다"; return 1
  fi
  log "clause-exec 복사 — $rel"
  return 0
}

apply_verify_scripts_stage() {
  # apply_verify_scripts_stage <alias> <apply worktree> <fixed commit> — before
  # an apply command runs, copy every `확인 스크립트` file of the target from
  # its main worktree to the same relative path of the apply worktree and
  # compare each copy's sha256 with its row. The apply worktree holds only the
  # fixed commit, so a command calling the script by its relative path would
  # not find it otherwise. 0 when every file was copied and matches, or when
  # the target has no such row (nothing is done); 1 with the reason on stdout
  # otherwise, and the command is not to run. Both apply executors — the
  # gate's supervisor and the driver's S9 — call this one function.
  local al="$1" wt="${2%/}" m="$3" root p h o
  [ -n "$(verify_script_pairs "$al")" ] || return 0
  root=$(alias_root "$al" 2>/dev/null) || root=''
  [ -n "$root" ] || { printf '대상 %s 의 메인 워크트리를 정하지 못했다' "$al"; return 1; }
  while IFS=$'\t' read -r p h; do
    [ -n "$p" ] || continue
    gate_clause_exec_copy_one "$root" "$wt" "$m" "$p" \
      || { printf '%s 를 적용 워크트리로 복사하지 못했다' "$p"; return 1; }
    o=$(verify_script_observed "$wt/$p")
    [ "$o" = "$h" ] || { printf '%s 의 사본 해시가 킥오프 때와 다르다 (기대 %s, 관측 %s)' "$p" "$h" "${o:-없음}"; return 1; }
  done <<EOF
$(verify_script_pairs "$al")
EOF
  return 0
}

apply_verify_scripts_fields() {
  # apply_verify_scripts_fields <alias> <apply worktree> <stdout file> <command>
  # — after a converged apply, the three fields its `적용=수렴` row carries when
  # the target has `확인 스크립트` rows, one `키=값` per line: `적용 출력`,
  # `적용 출력 sha256` and `적용 명령 sha256` (the command value's bytes with no
  # trailing newline). Nothing when the target has no such row. When a copy in
  # the apply worktree no longer has its row's bytes after the command, nothing
  # is printed and the reason goes to a warning: a step before the bound one may
  # have rewritten the script, so that apply is no evidence for a clause.
  local al="$1" wt="${2%/}" out="$3" cmd="$4" bad
  [ -n "$(verify_script_pairs "$al")" ] || return 0
  if bad=$(verify_script_tree_mismatch "$al" "$wt"); then :; else
    warn "적용 근거 필드를 쓰지 않습니다 — 명령 뒤 확인 스크립트 ${bad%%$'\t'*} 의 사본이 킥오프 해시와 다릅니다"
    return 0
  fi
  printf '%s\n' "적용 출력=$out" \
    "적용 출력 sha256=$(verify_script_observed "$out")" \
    "적용 명령 sha256=$(printf '%s' "$cmd" | shasum -a 256 | cut -d' ' -f1)"
}

manifest_plugin_allow_rows() {
  if manifest_memo_on; then manifest_memo_all "PA	"; return 0; fi
  grep -E '^- `플러그인 허용`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_failover_allow_rows() {
  # Every `계정 이전 허용` row, in manifest order: the accounts a person
  # accepted at kickoff as places a shift may move to while the seat lane is
  # at its usage limit. The row order is the list order the lane choice
  # breaks ties with.
  if manifest_memo_on; then manifest_memo_all "FA	"; return 0; fi
  grep -E '^- `계정 이전 허용`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_failover_accounts() {
  # The account ids of the `계정 이전 허용` rows, one per line, in row order.
  manifest_failover_allow_rows | sed -n 's/^- `계정 이전 허용` | 계정=\([a-z0-9-]*\) |.*/\1/p'
}

manifest_urgent_rows() {
  # Every `급한 런` row, in manifest order. A person's kickoff (or the hotfix
  # kickoff, or a successor carrying it over) marks the run urgent with it; the
  # check allows at most one, and the driver turns it into the run directory's
  # urgency marker that the router reads.
  if manifest_memo_on; then manifest_memo_all "UR	"; return 0; fi
  grep -E '^- `급한 런`' "$MANIFEST" </dev/null 2>/dev/null || true
}

manifest_urgent_source() {
  # The `출처` value of the `급한 런` row, or nothing when there is no row.
  manifest_urgent_rows | sed -n '1s/^- `급한 런` | 출처=\([^ |]*\) |.*/\1/p'
}

run_failover_allowed() {
  # True when this run may move a shift off the seat lane: the manifest
  # carries at least one `계정 이전 허용` row AND the run is routed. Either
  # missing turns every lane-choice branch off, so the run behaves as before.
  [ -n "$(manifest_failover_allow_rows)" ] || return 1
  run_routed
}

manifest_repair_rows() {
  if manifest_memo_on; then manifest_memo_all "RE	"; return 0; fi
  grep -E '^- `수리 사건`' "$MANIFEST" </dev/null 2>/dev/null || true
}

target_field() {
  # target_field <alias> <key>
  if manifest_memo_on; then
    local row
    while IFS= read -r row; do
      case "$row" in *"별칭=$1 "*|*"별칭=$1|"*|*"별칭=$1") ;; *) continue ;; esac
      manifest_row_fields "$row" "$2"
      break
    done <<EOF
$(manifest_targets)
EOF
    return 0
  fi
  manifest_targets | while IFS= read -r row; do
    case "$row" in *"별칭=$1 "*|*"별칭=$1|"*|*"별칭=$1") ;; *) continue ;; esac
    printf '%s' "$row" | tr '|' '\n' | sed -n "s/^ *$2=//p" | sed 's/[[:space:]]*$//'
    break
  done
}

target_field_into() {
  # target_field_into <out-var> <alias> <key> — what `$(target_field <alias>
  # <key>)` gives, assigned to <out-var>: from the memo with builtins only,
  # else the file form.
  if ! manifest_memo_on; then printf -v "$1" '%s' "$(target_field "$2" "$3")"; return 0; fi
  local __tfi_rows __tfi_row __tfi_v=''
  manifest_memo_all_into __tfi_rows "T	"
  while IFS= read -r __tfi_row; do
    case "$__tfi_row" in *"별칭=$2 "*|*"별칭=$2|"*|*"별칭=$2") ;; *) continue ;; esac
    manifest_row_fields_into __tfi_v "$__tfi_row" "$3"
    break
  done <<< "$__tfi_rows"
  printf -v "$1" '%s' "$__tfi_v"
}

target_aliases_into() {
  # target_aliases_into <out-var> — what `$(target_aliases)` gives, assigned to
  # <out-var>: from the memo with builtins only, else the file form.
  if ! manifest_memo_on; then printf -v "$1" '%s' "$(target_aliases)"; return 0; fi
  local __tai_rows __tai_row __tai_v __tai_acc=''
  manifest_memo_all_into __tai_rows "T	"
  while IFS= read -r __tai_row; do
    [ -n "$__tai_row" ] || continue
    manifest_row_fields_into __tai_v "$__tai_row" '별칭'
    [ -n "$__tai_v" ] || continue
    if [ -n "$__tai_acc" ]; then __tai_acc="$__tai_acc
"; fi
    __tai_acc="$__tai_acc$__tai_v"
  done <<< "$__tai_rows"
  printf -v "$1" '%s' "$__tai_acc"
}

manifest_target_row_raw() {
  # manifest_target_row_raw <alias> — the target row of that alias as it
  # stands, for a check that must see a `|` inside a value.
  local row
  while IFS= read -r row; do
    case "$row" in *"별칭=$1 "*|*"별칭=$1|"*|*"별칭=$1") ;; *) continue ;; esac
    printf '%s' "$row"
    return 0
  done <<EOF
$(manifest_targets)
EOF
}

manifest_target_row_raw_into() {
  # manifest_target_row_raw_into <out-var> <alias> — `manifest_target_row_raw`,
  # assigned to <out-var>: from the memo with builtins only, else the file form.
  if ! manifest_memo_on; then printf -v "$1" '%s' "$(manifest_target_row_raw "$2")"; return 0; fi
  local __trr_rows __trr_row __trr_v=''
  manifest_memo_all_into __trr_rows "T	"
  while IFS= read -r __trr_row; do
    case "$__trr_row" in *"별칭=$2 "*|*"별칭=$2|"*|*"별칭=$2") ;; *) continue ;; esac
    __trr_v="$__trr_row"
    break
  done <<< "$__trr_rows"
  printf -v "$1" '%s' "$__trr_v"
}

target_aliases() {
  # With the memo on, the aliases come from `target_aliases_into`, one per
  # line, with builtins only.
  if manifest_memo_on; then
    local __ta_v
    target_aliases_into __ta_v
    [ -z "$__ta_v" ] || printf '%s\n' "$__ta_v"
    return 0
  fi
  manifest_targets | tr '|' '\n' | sed -n 's/^ *별칭=//p' | sed 's/[[:space:]]*$//'
}

# The common git directories a session of this run may stand in, one per line:
# the origin-worktree header's, when the header is set and resolves, and every
# declared target row's `공통 git 디렉터리`. Empty values and repeats are left
# out. The manifest check's third test and the gate's admit refusal of a
# directory move both read this one list, so an admitted move can never land
# where the check then refuses. A target row's value is taken as declared; the
# manifest check's fourth test compares it with the repository it names.
manifest_allowed_common_dirs() {
  local dirs
  manifest_allowed_common_dirs_into dirs
  [ -z "$dirs" ] || printf '%s\n' "$dirs"
}

# dir_common_git_into <out-var> <dir> — the absolute common git directory of
# the repository <dir> is in, empty when it is in none: `git rev-parse` run in
# <dir> once per process, current directory and <dir>. The manifest check, the
# allowed-directory list, the path derivation and the target root all ask it
# of the same few directories within one call, and the answer is the
# repository's, which that call does not move. A new process asks git again.
# The memo holds one `<newline><cwd>|<dir><tab><answer><newline>` entry per
# directory; a key or answer holding a tab or newline is not kept.
DIR_COMMON_GIT_MEMO=""
dir_common_git_into() {
  local __dcg_k="$PWD|$2" __dcg_r
  case "$DIR_COMMON_GIT_MEMO" in
    *$'\n'"$__dcg_k"$'\t'*)
      __dcg_r=${DIR_COMMON_GIT_MEMO#*$'\n'"$__dcg_k"$'\t'}
      printf -v "$1" '%s' "${__dcg_r%%$'\n'*}"; return 0 ;;
  esac
  __dcg_r=$( { cd "$2" 2>/dev/null && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null; } || true)
  case "$__dcg_k$__dcg_r" in
    *$'\n'*|*$'\t'*) ;;
    *) DIR_COMMON_GIT_MEMO="$DIR_COMMON_GIT_MEMO"$'\n'"$__dcg_k"$'\t'"$__dcg_r"$'\n' ;;
  esac
  printf -v "$1" '%s' "$__dcg_r"
}

# manifest_allowed_common_dirs_into <out-var> — the same list, newline-joined
# with no trailing newline, assigned to <out-var>. Repeats are dropped in the
# shell; only the origin-worktree's `git rev-parse` runs as a process.
manifest_allowed_common_dirs_into() {
  local __acd_ow __acd_ow_cg='' __acd_as __acd_a __acd_cg __acd_all='' __acd_list='' __acd_d
  local __acd_nl='
'
  manifest_hdr_field_into __acd_ow 'origin-worktree'
  if [ -n "$__acd_ow" ]; then
    dir_common_git_into __acd_ow_cg "$__acd_ow"
    [ -z "$__acd_ow_cg" ] || __acd_all="$__acd_ow_cg$__acd_nl"
  fi
  target_aliases_into __acd_as
  for __acd_a in $__acd_as; do
    target_field_into __acd_cg "$__acd_a" '공통 git 디렉터리'
    [ -z "$__acd_cg" ] || __acd_all="$__acd_all$__acd_cg$__acd_nl"
  done
  # Line by line, empty lines and repeats dropped, first occurrence kept.
  while IFS= read -r __acd_d; do
    [ -n "$__acd_d" ] || continue
    case "$__acd_nl$__acd_list$__acd_nl" in *"$__acd_nl$__acd_d$__acd_nl"*) continue ;; esac
    if [ -n "$__acd_list" ]; then __acd_list="$__acd_list$__acd_nl"; fi
    __acd_list="$__acd_list$__acd_d"
  done <<< "$__acd_all"
  printf -v "$1" '%s' "$__acd_list"
}

canonical_targets() { manifest_targets | sed 's/[[:space:]]\{1,\}/ /g' | sort; }

binding_set_bytes() {
  # The frozen set, canonically serialized. NOT the plan — the router decides
  # the step graph one act at a time now, so a frozen plan would be a value that
  # is recorded and never compared, which is the exact defect class this
  # contract exists to remove.
  if manifest_memo_on; then binding_set_bytes_memo; return; fi
  local cc sb dc
  cc=$(manifest_field '인가' '비용 천장')
  sb=$(manifest_field '인가' '무진전 상한')
  dc=$(manifest_field '인가' '결정 수거 확정')
  {
    printf 'goal\t%s\n' "$(manifest_field '인가' '종료 지점')"
    manifest_clauses | sed 's/^/clause\t/'
    canonical_targets | sed 's/^/target\t/'
    manifest_rule_lines | sed 's/^/rule\t/'
    manifest_preauth_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/preauth\t/'
    # THE `자동 채택` ROWS ARE IN THE FROZEN SET, and they were not. Arm (a) of
    # the auto-adoption floor states its safety as four reasons, and the third —
    # "the binding digest covers it" — was false: of the six things serialized
    # here only `사전 인가` was row-shaped, so a row added to `## 인가` moved
    # nothing. One ordinary `워크트리쓰기` act could append a class to the
    # pre-adopted list and the comparison below would still pass, after which
    # every judgment of that class is adopted with no person and no
    # reversibility requirement.
    #
    # Scanned over the WHOLE file rather than the `## 인가` section, which is
    # deliberately wider than the section arm (a) honours: a row planted outside
    # that section is not honoured AND still moves the digest, so both spellings
    # of the tampering are visible. A manifest carrying no such row contributes
    # zero bytes, so this does not make an in-flight run non-conforming.
    manifest_autoadopt_rows_anywhere | sed 's/[[:space:]]\{1,\}/ /g;s/^/autoadopt\t/'
    # THE DESIGN ROSTER IS IN THE FROZEN SET, on the same terms as the rows
    # above. The unattended design stage builds its team from these rows with
    # nothing chosen, and `팀-구성` is a class no stage may adopt — so a roster
    # row any act could append mid-run would be a team composed without a person,
    # through the manifest instead of through a judgment. Scanned over the whole
    # file for the reason the `자동 채택` rows are, and conditional for the reason
    # the cost ceiling below is: a manifest with no such row contributes zero
    # bytes, so no in-flight run's digest moves, and the stage then uses the
    # default roster frozen in its own skill file.
    manifest_design_roster_rows_anywhere | sed 's/[[:space:]]\{1,\}/ /g;s/^/roster\t/'
    # THE BASE ROWS ARE IN THE FROZEN SET, on the same terms. `베이스 발행` is the
    # only carrier of "publish, and where" — the split stage reads nothing else —
    # so a row any act could rewrite mid-run would turn a document-only run into
    # one that writes to a tracker. `베이스 설계` binds a child run to the base it
    # was kicked off against. Both are whole-file scans and contribute zero bytes
    # when absent, so no in-flight manifest's digest moves.
    manifest_base_publish_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/basepub\t/'
    manifest_base_design_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/basedesign\t/'
    # THE `출처 티켓` ROWS ARE IN THE FROZEN SET, on the same terms. They name the
    # issues a pull request of this run closes or refers to, and the gate refuses
    # a pull request without those lines, so a row any act could rewrite mid-run
    # would let a run close an issue a person never named. Whole-file scan, zero
    # bytes when absent.
    manifest_source_ticket_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/srcticket\t/'
    # THE `확인 스크립트` ROWS ARE IN THE FROZEN SET, on the same terms. Each
    # freezes the bytes of a script a termination clause runs, and clause-exec
    # and the apply refuse a copy that differs from it; a row any act could
    # rewrite mid-run would let a stage change the evidence and its hash
    # together. Whole-file scan, zero bytes when absent.
    manifest_verify_script_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/verifyscript\t/'
    # THE ADOPTION ROWS ARE IN THE FROZEN SET, on the same terms. A `세그먼트
    # 입양` row lets this run plan a segment in a worktree and branch it did not
    # cut, so a row any act could append mid-run would hand the run a tree a
    # person never named. Whole-file scan, zero bytes when absent.
    manifest_adoption_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/adopt\t/'
    # THE `머지 입양` ROWS ARE IN THE FROZEN SET, on the same terms. A row names
    # a merge commit and a pull request head the planning act turns into a
    # review obligation of this run, so a row any act could rewrite mid-run would
    # let the run review, and close the obligation on, a merge nobody named.
    # Whole-file scan, zero bytes when absent.
    manifest_merge_adoption_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/mergeadopt\t/'
    # THE `강제 표면 승인` ROWS ARE IN THE FROZEN SET, on the same terms. Each
    # one is a person's approval of one enforcement-surface path's bytes on an
    # adopted branch, and the merge-time provenance check lets that path
    # through on it. A row any act could append mid-run would let a gate, hook
    # or instruction change into the base that no person saw. Whole-file scan,
    # zero bytes when absent.
    manifest_surface_approval_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/surfaceapproval\t/'
    # THE `선행 착지` ROWS ARE IN THE FROZEN SET, on the same terms. Each one is a
    # person's statement, taken at kickoff, that a predecessor slice landed
    # outside every run ledger, and the planning act turns it into a terminal
    # row this run builds on. A row any act could append mid-run would let a
    # dependent slice be dispatched over a predecessor nobody confirmed. A
    # whole-file scan, zero bytes when absent.
    manifest_predecessor_landing_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/predland\t/'
    # THE `재킥오프` ROW IS IN THE FROZEN SET, on the same terms. It is the
    # person's consent to automatic successors, with the chain cap and the
    # frozen length. Without it here, editing `연쇄 상한` or `길이` after kickoff
    # moved no digest, and the digest the person confirmed no longer covered what
    # they agreed to. Whole-file scan, zero bytes when absent, so a manifest
    # written before this row existed keeps its digest.
    manifest_rekick_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/rekick\t/'
    # THE `적용 프로브 코드` ROW IS IN THE FROZEN SET, on the same terms. It says
    # which probe exit codes mean "no apply needed" and "apply needed", and the
    # apply act runs an irreversible command on the second; a row any act could
    # rewrite mid-run would let a stage turn a failing probe into a pending
    # apply. A `## 요소` field would not do, because those fields are in no
    # digest. Whole-file scan, zero bytes when absent, so a manifest written
    # before this row existed keeps its digest and reads the default 0/2.
    # THE `적용 점검` ROW IS IN THE FROZEN SET, on the same terms. It records
    # that the kickoff ran the apply command's check mode and that it passed,
    # bound to the command, probe and entry-script bytes; the pre-apply check
    # compares the entry script against it. A row any act could rewrite mid-run
    # would let a stage swap the bytes the night's check compares against.
    # Whole-file scan, zero bytes when absent, so a manifest written before
    # this row existed keeps its digest. Both kinds go through one `sed`, which
    # tags each row by its own label, so this serialization costs every gate
    # entry the processes of one pipeline, not two; the output is the
    # `applycodes` lines followed by the `applycheck` lines, as two separate
    # pipelines wrote them.
    { manifest_apply_code_rows; manifest_apply_check_rows; } \
      | sed 's/[[:space:]]\{1,\}/ /g;/^- `적용 프로브 코드`/s/^/applycodes\t/;/^- `적용 점검`/s/^/applycheck\t/'
    # THE `라벨 인정` ROWS ARE IN THE FROZEN SET, on the same terms. Each is a
    # person's kickoff acknowledgement that a target's label-guarded check may be
    # passed by the run labelling the PR; the label act opens on nothing else. A
    # row any act could append mid-run would let a stage widen what the run may
    # label. Whole-file scan, zero bytes when absent, so a manifest written
    # before this row existed keeps its digest.
    manifest_label_ack_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/labelack\t/'
    # THE `플러그인 허용` ROWS ARE IN THE FROZEN SET, on the same terms. Each one
    # turns a user plugin on in every stage's settings, and the gate renders
    # those settings from these rows; a row any act could append mid-run would
    # load a plugin no person accepted at kickoff. Whole-file scan, zero bytes
    # when absent, so a manifest written before this row existed keeps its digest.
    manifest_plugin_allow_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/pluginallow\t/'
    # THE `계정 이전 허용` ROWS ARE IN THE FROZEN SET, on the same terms. Each one
    # names an account a shift may be moved to while the seat lane is at its
    # usage limit; a row any act could append mid-run would let the run spend
    # an account no person accepted at kickoff. Whole-file scan, zero bytes
    # when absent, so a manifest written before this row existed keeps its digest.
    manifest_failover_allow_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/failoverallow\t/'
    # THE `급한 런` ROW IS IN THE FROZEN SET, on the same terms, beside the
    # `계정 이전 허용` rows. It lets the run's stages go ahead of other waiters and
    # into a borrowed donor group's headroom; a row any act could append mid-run
    # would let a stage spend the person's interactive share no person accepted
    # at kickoff. Whole-file scan, zero bytes when absent, so a manifest written
    # before this row existed keeps its digest.
    manifest_urgent_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/urgent\t/'
    # THE `수리 사건` ROW IS IN THE FROZEN SET, on the same terms. It marks a run
    # the plugin started on its default consent, and the gate holds such a run's
    # authorization to that consent's bounds only while the row is there; a row
    # any act could rewrite or drop mid-run would move the run out of those
    # bounds or onto another event. Whole-file scan, zero bytes when absent, so a
    # manifest written before this row existed keeps its digest.
    manifest_repair_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/repair\t/'
    # THE FOUR REVIEWER ROWS ARE IN THE FROZEN SET, on the same terms. `리뷰 PR`
    # names the pull requests a reviewer run may post a review on, `리뷰 게시`
    # the posting form and the account it posts as, `리뷰 깊이` the review
    # depth, and `리뷰 문면` the hash of the wording file the renderer fills. A
    # row any act could rewrite mid-run would let a stage post on a pull
    # request, as an account or in words no person confirmed. Whole-file scans,
    # zero bytes when absent, so a manifest written before these rows existed
    # keeps its digest.
    manifest_review_pr_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/reviewpr\t/'
    manifest_review_post_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/reviewpost\t/'
    manifest_review_depth_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/reviewdepth\t/'
    manifest_review_format_rows | sed 's/[[:space:]]\{1,\}/ /g;s/^/reviewformat\t/'
    # THE COST CEILING IS IN THE FROZEN SET, because it is no longer a number in
    # a report — it is a bound that ENDS the run, and a ceiling anything can
    # raise mid-run is not a ceiling. It sits here for the same reason the
    # cutpoint and the deadline do.
    #
    # EMITTED ONLY WHEN PRESENT, by the same argument the auto-adoption rows
    # above make: a manifest written before this field was frozen contributes
    # zero bytes, so its digest does not move and an in-flight run does not
    # become non-conforming because the gate learned to freeze one more field.
    # An unconditional line would re-digest every such manifest at once, and the
    # run finds out on its next `snapshot` — in the middle of the night.
    [ -n "$cc" ] && printf 'cost\t%s\n' "$cc"
    # The stagnation bound joins on the same terms and for the same reason: it
    # ends the run, so a value anything can raise mid-run is not a bound.
    [ -n "$sb" ] && printf 'stagnation\t%s\n' "$sb"
    # The decision-collection confirmation mode joins on the same terms: `자동`
    # lets the seat answer a decision-collection record with no person, so a
    # value anything can flip mid-run would widen the seat's reach unseen. A
    # manifest without the line contributes zero bytes and reads as `수동`.
    [ -n "$dc" ] && printf 'decisionconfirm\t%s\n' "$dc"
    printf 'deadline\t%s\n' "$(manifest_field '인가' '벽시계 마감')"
  } | sort
}

binding_set_bytes_memo() {
  # `binding_set_bytes` over the manifest memo, by one `sed` and one `sort`.
  # The lines are the same: each row set's records, whitespace runs folded to
  # one space where the file form folds them, under the same prefix. The file
  # form sorts every line at the end, so the order the lines are gathered in
  # does not reach the output. The folding runs over all the folded sets at
  # once because `sed` reads line by line; the prefixes are put back by count.
  local __bsb_tags='C T P AW DR BP BD ST VS AD MD SA PL RK AC AK LA PA FA UR RE VP VG VD VF'
  local __bsb_names='clause target preauth autoadopt roster basepub basedesign srcticket verifyscript adopt mergeadopt surfaceapproval predland rekick applycodes applycheck labelack pluginallow failoverallow urgent repair reviewpr reviewpost reviewdepth reviewformat'
  local __bsb_raw='' __bsb_pfx='' __bsb_t __bsb_n __bsb_rest __bsb_rec __bsb_pre __bsb_out='' __bsb_v
  local __bsb_col __bsb_line __bsb_nl=$'\n'
  set -- $__bsb_names
  for __bsb_t in $__bsb_tags; do
    __bsb_pre="$__bsb_nl${__bsb_t}	"
    __bsb_rest="$MANIFEST_MEMO"
    while :; do
      case "$__bsb_rest" in *"$__bsb_pre"*) ;; *) break ;; esac
      __bsb_rest="${__bsb_rest#*"$__bsb_pre"}"
      __bsb_rec="${__bsb_rest%%"$__bsb_nl"*}"
      __bsb_raw="$__bsb_raw$__bsb_rec$__bsb_nl"
      __bsb_pfx="$__bsb_pfx$1$__bsb_nl"
    done
    shift
  done
  if [ -n "$__bsb_raw" ]; then
    __bsb_col=$(sed 's/[[:space:]]\{1,\}/ /g' <<< "${__bsb_raw%"$__bsb_nl"}")
    while [ -n "$__bsb_pfx" ]; do
      __bsb_pre="${__bsb_pfx%%"$__bsb_nl"*}"
      __bsb_pfx="${__bsb_pfx#*"$__bsb_nl"}"
      case "$__bsb_col" in
        *"$__bsb_nl"*) __bsb_line="${__bsb_col%%"$__bsb_nl"*}"; __bsb_col="${__bsb_col#*"$__bsb_nl"}" ;;
        *) __bsb_line="$__bsb_col"; __bsb_col='' ;;
      esac
      __bsb_out="$__bsb_out${__bsb_pre}	$__bsb_line$__bsb_nl"
    done
  fi
  __bsb_pre="${__bsb_nl}R	"
  __bsb_rest="$MANIFEST_MEMO"
  while :; do
    case "$__bsb_rest" in *"$__bsb_pre"*) ;; *) break ;; esac
    __bsb_rest="${__bsb_rest#*"$__bsb_pre"}"
    __bsb_out="${__bsb_out}rule	${__bsb_rest%%"$__bsb_nl"*}$__bsb_nl"
  done
  manifest_field_into __bsb_v '인가' '종료 지점'
  __bsb_out="${__bsb_out}goal	$__bsb_v$__bsb_nl"
  manifest_field_into __bsb_v '인가' '비용 천장'
  [ -z "$__bsb_v" ] || __bsb_out="${__bsb_out}cost	$__bsb_v$__bsb_nl"
  manifest_field_into __bsb_v '인가' '무진전 상한'
  [ -z "$__bsb_v" ] || __bsb_out="${__bsb_out}stagnation	$__bsb_v$__bsb_nl"
  manifest_field_into __bsb_v '인가' '결정 수거 확정'
  [ -z "$__bsb_v" ] || __bsb_out="${__bsb_out}decisionconfirm	$__bsb_v$__bsb_nl"
  manifest_field_into __bsb_v '인가' '벽시계 마감'
  __bsb_out="${__bsb_out}deadline	$__bsb_v"
  sort <<< "$__bsb_out"
}

manifest_clauses() {
  # The termination point decomposed into checkable clauses, frozen at kickoff.
  # A run is measured against these, so they are part of what may not move.
  manifest_clause_rows_raw | sed 's/[[:space:]]\{1,\}/ /g'
}

manifest_autoadopt_rows() {
  # The `자동 채택` rows INSIDE `## 인가`, and nowhere else.
  #
  # Arm (a)'s safety rests on "`## 인가` is exactly one" (rule 2 below), and a
  # whole-file scan does not inherit that guarantee: a row anywhere in the
  # document was honoured, so the uniqueness proof protected a section the
  # consumer was not reading. Confining both consumers — this floor's arm (a)
  # and rule 11's freeze-time check — to that one section is what makes the
  # guarantee load-bearing rather than decorative.
  if manifest_memo_on; then manifest_memo_all "AA	"; return 0; fi
  awk '
    $0 == "## 인가" { inb = 1; next }
    inb && /^## / { exit }
    inb && index($0, "- `자동 채택`") == 1 { print }
  ' "$MANIFEST" </dev/null 2>/dev/null || true
}

# ---------------------------------------------------------------------------
# The judgment-class vocabulary — thirteen values, closed, five of them named and
# forbidden.
#
# It is NOT `자율 승인.kind`. That field has never carried a classification: its
# declared eleven tokens appear zero times in the artifacts, roughly nine rows in
# ten leave it empty, and what does land there is the ACT KIND. A value moved
# onto a polluted field inherits the pollution — arm (a) of the auto-adoption
# floor asks "did the manifest declare this class in advance", so a field that
# also carries the act kind lets one manifest line reading `종류=skill`
# auto-adopt every stage dispatch there is. The ledger is append-only, so the
# rows already written can never be repaired; a NEW field starts with zero
# legacy rows, which is what lets a lint assert the closed set without an
# exception.
#
# THE FORBIDDEN VALUES STAY IN THE VOCABULARY. Leaving them out does not
# stop the decision from being made — it forces whoever records it to borrow a
# permitted token, and that is the leak. Named and forbidden, the leak arrives
# as a refusal instead.
#
# It lives HERE and not in gate.sh because it has two consumers that cannot
# share a copy: `check_manifest` below runs on the driver's own path as well as
# inside the gate, and `gate_record_row` runs only inside the gate. gate.sh
# sources this file for its definitions, so one declaration reaches both — the
# same arrangement `CUTPOINTS` already has, and for the same reason.
#
# `구속-이탈` is the one class whose reader is not the judgment floor but the
# `halt-answer` act: an implement stage that stopped on a binding-tier conflict
# (CFI-U3 BT-STOP) offers `재수렴`, and a `자동 채택` row of this class lets the
# routing shift carry that answer itself instead of ending on a person. It is
# permitted because re-convergence is a scoped repair inside the same run that
# leaves its own `중단 답` row and stage rows. The row's `상한` bounds it: the
# gate counts only the key's automatic `재수렴` answers against it (`없음` is
# unbounded), and a second `재수렴` to the same halt record after the first one
# was re-converged still goes to a person.
#
# `사람-결정` and `시각-승인` are forbidden for a different reason than the other
# three. They hand a risk to the user; these two are questions only a person
# answers. They sit in the forbidden list so that every check that already
# refuses by membership — `check_manifest` rule 11, `gate_autoadopt_ok`,
# kickoff-defaults — refuses a `자동 채택` row of them unchanged, and
# `JUDGMENT_CLASSES_PERSON` names them apart as a SET so the gate can HOLD such
# an approval at `대기` instead of refusing it at issue. Every reader of the
# hold, the issue rule and termination clause 2 asks membership of that set
# (`judgment_class_person`); the reading of an answer — the cited answer, the
# free-input spend and close, the re-plan bound — belongs to `사람-결정` alone
# and compares the literal. `시각-승인` differs in one thing: it is closed by the
# sidecar's implementation-approval predicate, never by a person's free text.
readonly JUDGMENT_CLASSES="문서-신선도 감사-발견 심각도-조정 잔여-항목 인용-갱신 스테이지-재시도 팀-구성 시각-면제 설계-쟁점 설계-골격 구속-이탈 사람-결정 시각-승인"
readonly JUDGMENT_CLASSES_FORBIDDEN="팀-구성 시각-면제 설계-골격 사람-결정 시각-승인"
readonly JUDGMENT_CLASSES_PERSON="사람-결정 시각-승인"

# THE TWO COMPARISONS FAIL IN OPPOSITE DIRECTIONS, and that is what closes the
# hole rather than narrowing it. Both used to be a space-padded substring test
# over the vocabulary string, so a value carrying a space matched whenever the
# tokens it named happened to be ADJACENT in that string. The vocabulary then
# ended `… 스테이지-재시도 팀-구성 시각-면제`, so `스테이지-재시도 팀-구성` was inside
# the vocabulary; the forbidden string is `팀-구성 시각-면제`, which does not
# contain it, so the same value was also not forbidden. One value passed the
# permission check and escaped the prohibition at once, and `팀-구성` — a class
# named precisely so that recording it arrives as a refusal — went through.
#
# Whichever question a caller asks first, a multi-token value is now refused:
# outside the vocabulary here, forbidden there. Neither answer depends on the
# other being consulted.
judgment_class_ok() {
  local t
  for t in $JUDGMENT_CLASSES; do
    if [ "$t" = "$1" ]; then return 0; fi
  done
  return 1
}

judgment_class_person() {
  local t
  for t in $JUDGMENT_CLASSES_PERSON; do
    if [ "$t" = "$1" ]; then return 0; fi
  done
  return 1
}

judgment_class_forbidden() {
  local t
  # A value carrying whitespace cannot name one class, so it is refused here
  # rather than falling through to the token loop — a caller that asks only this
  # question must not be where the hole reopens.
  case "$1" in *[[:space:]]*) return 0 ;; esac
  for t in $JUDGMENT_CLASSES_FORBIDDEN; do
    if [ "$t" = "$1" ]; then return 0; fi
  done
  return 1
}

# The conjunction. Order matters: the ownership proof comes before anything that
# would act on the file's contents.
# A warning that fires ONCE PER RUN rather than once per gate entry.
#
# `check_manifest` re-runs on every gate entry, so a warning emitted there lands
# in the morning report once per act — hundreds of identical lines, which buries
# the report and makes the warning stop being read. A warning nobody reads is
# not a warning, and the distinction it was placed there to draw ("not checked"
# vs "checked and inert") is exactly what is lost.
#
# The sentinel is a DIRECTORY and `mkdir` is both the test and the claim, in one
# atomic step. A `[ -e ]` test followed by a create is two steps, and two gate
# entries racing through the gap both pass the test.
#
# FAIL-OPEN when the sentinel cannot be made. This runs BEFORE the run directory
# is initialized, so on the first entry this is the writer that creates it; if
# there is no run id yet, or the state root is not writable, the warning goes out
# unsuppressed. A duplicated warning is a nuisance and a lost one is the failure
# the warning exists to prevent, so the tie goes to speaking.
warn_once() {
  # warn_once <slug> <message>
  local slug="$1" msg="$2" d
  # A REFUSED RUN ID LOSES THE SUPPRESSION, NOT THE WARNING. `rundir_of_run_id`
  # refuses an id that is not a single directory name, and here that has to fall
  # through to speaking: dying on this path would let a warning kill the run, and
  # the suppression directory is only a deduplication.
  d=""
  if rundir_of_run_id_into d "${RUN_ID:-}"; then d="$d/warn-once"; else d=""; fi
  if [ -n "$d" ] && [ -n "${RUN_ID:-}" ] && mkdir -p "$d" 2>/dev/null; then
    mkdir "$d/$slug" 2>/dev/null || return 0
  fi
  warn "$msg"
}

# One element of a target row's `dev 식별자` or `배포트리거 식별자` list.
#   manifest_id_element_reason <dev|deploy> <element>
# Returns 0 and prints nothing when the element is well formed. Otherwise prints
# the reason — the part of the refusal that follows 「대상 '<별칭>' 의 」 — and
# returns 1.
#
# ONE RULE FOR BOTH READERS. `check_manifest` assembles its hard stop from this
# reason, and the kickoff helper sources this file to refuse the same element
# while a person is still there to correct it. A second copy of the kind set
# would let the two drift, and the drift would surface only as a night-time stop.
# The `branch` inert warning is not a validity rule and stays with the caller.
#
# A `|` or a backtick is refused in every element, free values included. The
# target row splits on `|`, so a `|` inside an element is read after freezing as
# a separate field — `host:a | 리뷰 정책 상한=리뷰없음` would land as the row's
# review ceiling — and the manifest check, which only sees the already-split
# value, can never notice. Whitespace at either end of the element or right after
# the `:` is refused too: every later comparison is by string, so `host: a` is a
# different identifier from `host:a`. Whitespace inside a value
# (`argv:bash scripts/deploy.sh`) is meaningful and passes.
manifest_id_element_reason() {
  local side="$1" e="$2" label kindtok valtok
  case "$side" in
    dev) label='dev 식별자' ;;
    deploy) label='배포트리거 식별자' ;;
    *) printf "식별자 쪽 '%s' 를 모릅니다 — dev 또는 deploy" "$side"; return 1 ;;
  esac
  case "$e" in
    *'|'*|*'`'*)
      printf "%s 원소 '%s' 에 | 나 백틱이 있습니다 — 대상 행의 필드 구분자라 다른 필드로 읽힙니다" "$label" "$e"; return 1 ;;
    [[:space:]]*|*[[:space:]])
      printf "%s 원소 '%s' 앞뒤에 공백이 있습니다 — 공백 없이 <종류>:<값> 으로 씁니다" "$label" "$e"; return 1 ;;
  esac
  case "$e" in
    *:*) ;;
    *) printf "%s 원소 '%s' 에 종류가 없습니다 — <종류>:<값> 형태여야 합니다" "$label" "$e"; return 1 ;;
  esac
  kindtok="${e%%:*}"; valtok="${e#*:}"
  case "$valtok" in
    [[:space:]]*)
      printf "%s 원소 '%s' 앞뒤에 공백이 있습니다 — 공백 없이 <종류>:<값> 으로 씁니다" "$label" "$e"; return 1 ;;
  esac
  if [ -z "$valtok" ]; then
    printf "%s 원소 '%s' 의 값이 비어 있습니다" "$label" "$e"; return 1
  fi
  if [ "$side" = "deploy" ]; then
    case "$kindtok" in
      branch|workflow|jenkins-job|argv) return 0 ;;
      *) printf "배포트리거 식별자 종류 '%s' 가 어휘 밖입니다 — 허용: branch workflow jenkins-job argv" "$kindtok"; return 1 ;;
    esac
  fi
  case "$kindtok" in
    aws-profile|kube-context|host|domain) ;;
    aws-account)
      case "$valtok" in
        *[!0-9]*) printf "aws-account '%s' 가 숫자가 아닙니다" "$valtok"; return 1 ;;
      esac
      if [ "${#valtok}" -ne 12 ]; then
        printf "aws-account '%s' 가 12자리가 아닙니다" "$valtok"; return 1
      fi ;;
    dir)
      case "$valtok" in
        /*) ;;
        *) printf "dev 식별자 dir '%s' 가 절대 경로가 아닙니다" "$valtok"; return 1 ;;
      esac ;;
    *) printf "dev 식별자 종류 '%s' 가 어휘 밖입니다 — 허용: aws-profile aws-account kube-context host domain dir" "$kindtok"; return 1 ;;
  esac
  return 0
}

check_manifest() {
  [ -f "$MANIFEST" ] || die "매니페스트가 없습니다: $MANIFEST"

  # 1 — kind token, strict equality. One refusal site whichever reader answers.
  local kind_ok=0 kind_rec
  if manifest_memo_on; then
    manifest_memo_one_into kind_rec "K	"
    if [ -n "$kind_rec" ]; then kind_ok=1; fi
  else
    if grep -q 'cc-run-manifest v1' "$MANIFEST" </dev/null; then kind_ok=1; fi
  fi
  [ "$kind_ok" = 1 ] || die "매니페스트 kind 토큰 불일치 — cc-run-manifest v1 이 아니다"

  # 10 — ownership proof, FAIL-CLOSED, and before the tie-break.
  # This kind is about a RUN, not a document, so `owner-doc=` cannot be the
  # proof: a run may have no document at all. The pair below replaces it, and
  # replacing the proof is not the same as dropping it.
  local h_run h_anchor b_val
  manifest_hdr_field_into h_run 'run-id'; manifest_hdr_field_into h_anchor 'anchor-key'
  [ -n "$h_run" ]    || die "매니페스트 헤더에 run-id= 이 없습니다 — fail-closed"
  [ -n "$h_anchor" ] || die "매니페스트 헤더에 anchor-key= 가 없습니다 — fail-closed"
  manifest_field_into b_val '런 정체' '런 id'
  [ "$h_run" = "$b_val" ] \
    || die "헤더 run-id= 와 본문 「런 id」가 다릅니다"
  manifest_field_into b_val '런 정체' '앵커 키'
  [ "$h_anchor" = "$b_val" ] \
    || die "헤더 anchor-key= 와 본문 「앵커 키」가 다릅니다"
  RUN_ID="$h_run"; ANCHOR_KEY="$h_anchor"
  manifest_field_into ANCHOR_KIND '런 정체' '앵커 종류'

  # `owner-doc=` IS CHECKED HERE BECAUSE THE GATE TREATS IT AS ITS SOLE AUTHORITY.
  # The grant's ownership proof is decided by comparing the grant against this
  # header field and against nothing else, and this preflight compared every other
  # header field against the body while leaving that one alone. A manifest that
  # omits it therefore passed, the driver logged a clean start, and then every act
  # the run made was refused because the reader on the other side got an empty
  # string — the run was dead on arrival with the real cause recorded nowhere.
  # The body's `설계 문서` is the value it must agree with, `(없음)` being the
  # explicit absence marker rather than an omission.
  local h_owner b_owner
  manifest_hdr_field_into h_owner 'owner-doc'
  [ -n "$h_owner" ] || die "매니페스트 헤더에 owner-doc= 이 없습니다 — fail-closed"
  manifest_field_into b_owner '요소' '설계 문서'
  case "$b_owner" in ''|'(없음)') b_owner='(없음)' ;; esac
  [ "$h_owner" = "$b_owner" ] \
    || die "헤더 owner-doc= 와 본문 「설계 문서」가 다릅니다: '$h_owner' vs '$b_owner'"

  # 2 — exactly one authorization block. No append form exists, so a second is
  # not residue from a normal path; it is tampering.
  local n
  if manifest_memo_on; then manifest_memo_one_into n "N	"; else n=$(grep -cE '^## 인가$' "$MANIFEST" </dev/null || true); fi
  [ "$n" = "1" ] || die "매니페스트에 「## 인가」 절이 ${n}개 — 정확히 하나여야 합니다"

  # 3 — origin-worktree tie-break, FAIL-OPEN by design (see the note above).
  local ow
  manifest_hdr_field_into ow 'origin-worktree'
  # THE TIE-BREAK IS ABOUT REPOSITORIES, NOT DIRECTORIES. The current
  # directory's common git directory must be one of the run's declared
  # repositories: the origin-worktree's, or any target row's `공통 git
  # 디렉터리` (`manifest_allowed_common_dirs`). Pinning to one exact worktree
  # made two contract rules unsatisfiable at once — a segment stage starts in a
  # linked worktree and the audit stage in the home worktree — and pinning to
  # the origin repository alone trapped a session that had moved into another
  # declared target's worktree: every gate call after the move died here, while
  # the gate's acts already run in that target's worktree through `--target`.
  #
  # What the check exists for survives the widening. The sidecar paths derive
  # from `<base>` — the parent of the origin-worktree's common git directory —
  # and that derivation reads the header, not the current directory, so no
  # state fans out. A target row's declared value cannot widen the set falsely:
  # the fourth check below compares it with the repository its main worktree is
  # in. A directory of an undeclared repository, or one outside any git
  # repository, still fails, which is the case the check was written for.
  local ow_cg cur_cg
  dir_common_git_into ow_cg "$ow"
  if [ -n "$ow" ] && [ -z "$ow_cg" ]; then
    die "매니페스트 origin-worktree= 가 git 저장소가 아닙니다: $ow"
  fi
  if [ -n "$ow" ]; then
    cur_cg=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)
    local acd
    manifest_allowed_common_dirs_into acd
    if [ -z "$cur_cg" ] || ! case "
$acd
" in *"
$cur_cg
"*) true ;; *) false ;; esac; then
      # The repair belongs in the message. A session that wants to read or act
      # in another declared target does not move there — it stays where it
      # started and names the target with `--target`·`--segment`, and the gate
      # runs the act in that target's worktree.
      die "현재 디렉터리가 매니페스트에 선언된 어느 대상의 레포도 아닙니다: $(pwd) — 선언된 대상 레포의 워크트리는 허용되지만 다른 레포나 git 저장소가 아닌 디렉터리에서는 행위할 수 없습니다. 게이트 행위는 --target·--segment 로 지목한 대상의 워크트리에서 돌므로, 다른 대상은 그 자리에 머문 채 --target 으로 지목하세요"
    fi
  fi

  # 4 — target preflight. A declared repo set with no verification leaves the
  # silent-`.` fallback alive, so this is a hard stop BEFORE the driver starts.
  local a wt cg ewt t_aliases t_cut
  target_aliases_into t_aliases
  for a in $t_aliases; do
    target_field_into wt "$a" '메인 워크트리'
    target_field_into cg "$a" '공통 git 디렉터리'
    [ -d "$wt" ] || die "대상 '$a' 의 메인 워크트리가 없습니다: $wt"
    [ "$(cd "$wt" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$cg" ] \
      || die "대상 '$a' 의 공통 git 디렉터리가 선언값과 다릅니다: $cg"
    # The EXECUTION worktree, when the row declares one. It is optional and
    # defaults to the main worktree, so a single-worktree repository declares
    # nothing; it exists because the two duties that field used to carry pull in
    # opposite directions. The sidecar path must converge on the MAIN worktree
    # so that N linked worktrees of one repository do not split the state a
    # single writer owns — and the act must run where the branch actually IS,
    # which for a pr or branch anchor is never the main worktree, because git
    # refuses to check a branch out twice.
    #
    # Verified against the SAME common git directory: an execution worktree in a
    # different repository would be a second target wearing the first one's
    # cutpoint.
    target_field_into ewt "$a" '실행 워크트리'
    if [ -n "$ewt" ] && [ "$ewt" != "(없음)" ]; then
      [ -d "$ewt" ] || die "대상 '$a' 의 실행 워크트리가 없습니다: $ewt"
      [ "$(cd "$ewt" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" = "$cg" ] \
        || die "대상 '$a' 의 실행 워크트리가 같은 레포가 아닙니다: $ewt"
    fi
    # 7 — every cutpoint token is in the vocabulary.
    target_field_into t_cut "$a" '절단점'
    cutpoint_index_into t_cut "$t_cut" \
      || die "대상 '$a' 의 절단점 토큰이 어휘에 없습니다"
  done

  # THE CACHED STRETCHES. From here on, the stretches between a `pc_run` test
  # and its `fi` read nothing but the manifest bytes and the files
  # `PRECACHE_INPUTS` names. They are skipped when the run directory's cache
  # holds a verdict for those same bytes (`precache_load`); otherwise they run,
  # and a pass in which none of them printed a warning is offered to the cache.
  # The git checks above and the stretches outside them run on every call. The
  # stretches are not indented under their test so that each check keeps the
  # place it always had.
  local pc_run=1 pc_quiet=1 pc_w0 pc_ap_who
  [ "$PRECACHE_VERDICT" != 1 ] || pc_run=0
  manifest_field_into pc_ap_who '요소' '적용 주체'
  pc_w0=${WARN_COUNT:-0}
  if [ "$pc_run" = 1 ]; then
  # 5·6 — the two digests that are computed, recorded, AND compared. Without
  # this the fields ship in the state the binding-surface digest was in.
  local tm_have tm_want
  tm_have=$(canonical_targets | shasum -a 256); tm_have=${tm_have%% *}
  manifest_field_into tm_want '대상' '대상 맵 다이제스트'
  [ "$tm_have" = "$tm_want" ] \
    || die "대상 맵 다이제스트가 대상 행과 일치하지 않습니다"
  # `구속 다이제스트` is optional ONLY while a manifest written before this field
  # existed can still be read; when present it is compared, and a present-but-
  # wrong value is a hard stop. An absent one is reported rather than passed
  # over in silence, because "not checked" and "checked and fine" must not look
  # the same in the log.
  local bd bd_have
  manifest_field_into bd '인가' '구속 다이제스트'
  if [ -n "$bd" ]; then
    bd_have=$(binding_set_bytes | shasum -a 256); bd_have=${bd_have%% *}
    [ "$bd_have" = "$bd" ] \
      || die "구속 다이제스트가 얼린 집합과 일치하지 않습니다 — 목표·종료 절·대상·룰 설정·사전 인가·수리 사건·설계 로스터·베이스 발행·베이스 설계·출처 티켓·확인 스크립트·세그먼트 입양·머지 입양·강제 표면 승인·선행 착지·재킥오프·적용 프로브 코드·적용 점검·라벨 인정·플러그인 허용·계정 이전 허용·급한 런·리뷰 PR·리뷰 게시·리뷰 깊이·리뷰 문면·마감 중 하나가 움직였습니다"
  else
    warn "매니페스트에 구속 다이제스트가 없습니다 — 얼린 집합을 대조하지 않고 진행합니다"
  fi

  # 8 — absolute deadline. `없음` is refused: a comment saying "required" means
  # nothing while a validator accepts the absent value.
  local dl
  manifest_field_into dl '인가' '벽시계 마감'
  [ -n "$dl" ] && [ "$dl" != "없음" ] || die "벽시계 마감이 없습니다 — 「없음」은 받지 않습니다"
  # THE ZONE IS REQUIRED AND THE MATCH IS ANCHORED AT BOTH ENDS. Without the tail
  # this accepted `…T18:00:00` with no zone at all, and the reader takes the
  # offset from the characters after the seconds — absent, it reads as UTC. A
  # deadline a person wrote in local time is then enforced hours from where they
  # meant it, in the direction nothing announces. Anchoring only the head also
  # let trailing bytes ride along into a value the comparison never sees.
  # A one-line value is matched in the shell; a value of several lines keeps
  # `grep`'s any-line reading.
  local dl_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(Z|[+-][0-9]{2}:[0-9]{2})$'
  case "$dl" in
    *"
"*) printf '%s' "$dl" | grep -E "$dl_re" >/dev/null ;;
    *) [[ "$dl" =~ $dl_re ]] ;;
  esac \
    || die "벽시계 마감이 절대 타임스탬프로 파싱되지 않습니다: $dl (받는 형태는 …T00:00:00Z 또는 …T00:00:00+09:00 입니다)"
  # THE SHAPE IS NOT THE VALUE. `T24:00:00`, month 13, `09-31` and `+99:99` all
  # match the pattern above, and the driver's reader cannot place any of them on
  # the clock. It is asked here, with the very function the run will use, so a
  # deadline that passes this check is one the run can enforce.
  [ -n "$(deadline_instant "$dl")" ] \
    || die "벽시계 마감이 실제 시각이 아닙니다: $dl (달력에 없는 날짜·시각이거나 오프셋이 ±14:00 을 넘습니다)"

  # 9 — an apply with no probe is refused at kickoff.
  local ap_who ap_v
  manifest_field_into ap_who '요소' '적용 주체'
  if [ "$ap_who" = "파이프라인" ]; then
    manifest_field_into ap_v '요소' '적용 지점'
    [ -n "$ap_v" ] || die "적용 주체가 파이프라인인데 적용 지점이 없습니다"
    manifest_field_into ap_v '요소' '적용 프로브'
    [ -n "$ap_v" ] || die "적용 주체가 파이프라인인데 적용 프로브가 없습니다"
  fi
  # 9 (cont.) — which of the two forms the apply fields are in, whoever the
  # actor is. Every later reader picks its values by this answer, so a manifest
  # that is half one form and half the other is refused here.
  apply_manifest_form_check
  # 9 (cont.) — the probe's exit-code mapping. Absent, only 0 is defined (the
  # apply is not needed) and no code says it is needed. A present row that does
  # not parse, or carries 1 or 2, is a hard stop, never a silent default: the
  # person froze a meaning, and running another reading instead would apply on
  # a code they said meant something else.
  apply_code_rows_check
  fi
  [ "${WARN_COUNT:-0}" = "$pc_w0" ] || pc_quiet=0
  # 9 (cont.) — the kickoff's apply check. A pipeline apply freezes only with
  # a passing `적용 점검` row bound to the present command and probe bytes: one
  # for the manifest in the one-line form, one for every deploy target in the
  # per-target form, whose deploy targets the design document can add to.
  # The caller tests `적용 주체` from the value read above, so a manifest whose
  # apply is not the pipeline's starts no process for this check at any gate
  # entry. It reads files beyond the manifest, so it runs on every call.
  [ "$pc_ap_who" != "파이프라인" ] || apply_check_row_check
  pc_w0=${WARN_COUNT:-0}
  if [ "$pc_run" = 1 ]; then
  # 9 (cont.) — the `라벨 인정` rows' shape. A row the gate cannot match exactly
  # would acknowledge nothing, or the wrong check, so it is refused at kickoff.
  label_ack_row_check
  # 9 (cont.) — a `종료 절` row's `근거 실행` binding. A shape no `사전 인가`
  # row covers binds the clause to an execution the run can never open.
  clause_binding_check
  clause_postrun_check
  # 9 (cont.) — the `사전 인가` rows' new-form fields. A new-form row decides
  # where an act lands and runs its cleanup with no person, so a row that would
  # freeze with no effect, open every program, or run a cleanup through a shell
  # is refused here, the same way the kickoff helper refuses it.
  preauth_row_check

  # 11 — the `자동 채택` rows, checked at FREEZE TIME and nowhere else.
  #
  # Deciding mechanically, at the moment a judgment is made, whether it hands
  # risk to the user is impossible: the only inputs available — the option
  # labels and the question text — are authored by the party the check would
  # bind. At freeze time it is much closer to mechanical, because the manifest is
  # written while a person is present and has no append form afterwards. That
  # asymmetry is the larger half of the safety argument for arm (a) of the
  # auto-adoption floor, so the check belongs here and rests on no runtime
  # self-declaration.
  #
  # It is not the WHOLE argument, and saying so is the repair. "No append form"
  # describes the kickoff writer, not the file: nothing stops a `워크트리쓰기`
  # act from appending a line, and this check re-runs on every gate entry rather
  # than only at kickoff, so a planted row would be re-inspected and — for the
  # six permitted classes — passed. What actually holds the line is the binding
  # digest now covering these rows, plus `인가-자기확장-금지` refusing a write to
  # the manifest at all.
  #
  # Scanned through `manifest_autoadopt_rows`, so "exactly one `## 인가`" and
  # "the rows this floor honours" are statements about the same bytes.
  local aline acls
  while IFS= read -r aline; do
    # A manifest with no such row feeds this loop one empty line, which is the
    # normal case and not a row missing a field.
    [ -n "$aline" ] || continue
    acls=$(printf '%s' "$aline" | tr '|' '\n' | sed -n 's/^ *판단 부류=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ -n "$acls" ] || die "「자동 채택」 행에 「판단 부류」가 없습니다: $aline"
    if ! judgment_class_ok "$acls"; then
      die "「자동 채택」 행의 판단 부류가 어휘 밖입니다: $acls — 허용: $JUDGMENT_CLASSES"
    fi
    if judgment_class_forbidden "$acls"; then
      die "「자동 채택」으로 선언할 수 없는 판단 부류입니다: $acls — 위험을 사용자에게 넘기는 결정은 미리 채택하지 않습니다"
    fi
  done <<EOF
$(manifest_autoadopt_rows)
EOF

  # 12 — the review policy ceiling on the target rows, in three branches.
  #
  # The ceiling lives on the target row because that is one of the few surfaces
  # where a NEW key actually enters the frozen set. A plain `**키**: 값` line
  # inside `## 인가` moves neither digest, so a ceiling written in the most
  # natural-looking place would freeze nothing and the tamper-evidence argument
  # for it would be false.
  local rc_tok rc_i rc_cut rc_merge rc_any_none=0
  cutpoint_index_into rc_merge '머지' || die "절단점 어휘에 '머지' 가 없습니다"
  for a in $t_aliases; do
    target_field_into rc_tok "$a" '리뷰 정책 상한'
    # ABSENCE IS NOT A VIOLATION. The field is optional and its absence means the
    # strictest value, which is what keeps every manifest written before this
    # field existed valid without a migration.
    [ -n "$rc_tok" ] || continue
    # (a) HARD STOP on a token outside the vocabulary. A typo read as "the
    # strictest value" is a declaration the operator made and the machine
    # ignored, and that is the symptom this whole axis exists to remove.
    rc_i=$(review_policy_index "$rc_tok") \
      || die "대상 '$a' 의 리뷰 정책 상한 토큰이 어휘에 없습니다: '$rc_tok' — 허용 토큰: $REVIEW_POLICIES"
    # (b) WARNING when the target cannot reach a merge at all. The value is
    # harmlessly inert there, so refusing would make a manifest unfit for having
    # declared something it will never use — but "not checked" and "checked and
    # inert" must not read the same in the log.
    target_field_into t_cut "$a" '절단점'
    cutpoint_index_into rc_cut "$t_cut" || rc_cut=""
    if [ -n "$rc_cut" ] && [ "$rc_cut" -lt "$rc_merge" ]; then
      warn_once 'ceiling-below-merge' \
        "대상 '$a' 의 절단점이 「머지」 미만인데 리뷰 정책 상한 '$rc_tok' 을 선언했습니다 — 그 값은 불활성입니다"
    fi
    [ "$rc_tok" = "리뷰없음" ] && rc_any_none=1
  done
  # (c) HARD STOP on the one combination that cannot terminate. A run whose
  # apply is performed BY THE PIPELINE, against a target free to skip review
  # altogether, is stopped by a rule the manifest cannot turn off — so the apply
  # is never performed and the run has no ending it can propose. That failure
  # only becomes visible in the morning, which is why it is judged here, at
  # kickoff, from two frozen declarations.
  #
  # CONSERVATIVE BY NECESSITY AND NOT BY CHOICE. In the one-line form all three
  # apply declarations are run-scope and none of them carries a target alias,
  # and no target row carries an apply field — so "which target receives the
  # apply" is not derivable at this point. Refusing when ANY target holds the
  # loose ceiling is the only implementable shape there, and the per-target form
  # is held to the same one: its apply actor is still a single run-wide
  # declaration. The price is over-refusal: a sibling target
  # with nothing to do with the apply can stop the run. That price is paid
  # because the error in the other direction is a run that cannot end.
  if [ "$rc_any_none" = "1" ] && [ "$ap_who" = "파이프라인" ]; then
    die "적용 주체가 파이프라인인데 리뷰 정책 상한이 「리뷰없음」인 대상이 있습니다 — 그 조합은 끌 수 없는 룰에 막혀 적용을 수행할 수 없고 런이 종단하지 못합니다"
  fi
  fi
  [ "${WARN_COUNT:-0}" = "$pc_w0" ] || pc_quiet=0

  # 13 — `## 룰 설정` keys naming rules that cannot be turned off.
  #
  # A SEPARATE numbered condition rather than a fourth branch of 12: it reads a
  # different section entirely and has nothing to do with the ceiling, so folded
  # under the ceiling's name the next reader would not find it.
  #
  # WARNING RATHER THAN A HARD STOP, because such keys already sit in frozen
  # manifests and a manifest has no amendment form — refusing would make a run
  # in flight permanently unfit with no way back. The key is INERT (the enable
  # check returns for these names before it reads any setting) and yet HASHED
  # (the binding digest scans the whole file for `켬`/`끔` values, not just the
  # section), so it freezes a line that means nothing. That is worth saying once.
  #
  # THE KEY SET IS DERIVED FROM THE DECLARATIONS and never from a list written
  # here. A list goes stale the moment the catalog grows, which is exactly how
  # the count in the prose fell behind the count in the code.
  #
  # THE VALUE IS NOT ASSUMED TO SIT ON THE KEY LINE. A declaration may answer in a
  # block, and a one-line predicate reads that as no answer at all — so the rule
  # joins the un-switchable set, and the operator is told the setting is inert
  # while the gate is in fact reading it. That misinforms in the direction that
  # leaves a merge gate believed to be on after it was switched off.
  #
  # NAMES ARE COMPARED NORMALISED on both sides (`rule_catalog`,
  # `rule_setting_value`), so a key typed in either Unicode form and a catalog
  # whose file names arrived decomposed still meet. A key that meets no rule at
  # all is said once as well: it switches nothing, and a person who typed it
  # believes it switched something.
  #
  # THE SECTION IS READ BEFORE THE CATALOG. Both warnings need at least one key,
  # and this check runs on every gate call, so a manifest with no `## 룰 설정`
  # key lines builds no catalog here and starts no normalisation process.
  local rcat rline rf rname rkeys rk rnames nl='
' tab='	'
  rule_setting_load
  if [ -n "$RULE_SETTING_TAB" ]; then
    rcat=$(rule_catalog "$ORCH_DIR/rules")
    rnames="$nl"
    rkeys="$rcat"
    while [ -n "$rkeys" ]; do
      rline=${rkeys%%"$nl"*}
      case "$rkeys" in *"$nl"*) rkeys=${rkeys#*"$nl"} ;; *) rkeys="" ;; esac
      rf=${rline%%"$tab"*}; rname=${rline#*"$tab"}
      rnames="$rnames$rname$nl"
      [ -f "$rf" ] || continue
      case "$(rule_switchable_value "$rf")" in 예*) continue ;; esac
      [ -n "$(rule_setting_value "$rname")" ] || continue
      warn_once 'rule-setting-inert' \
        "「룰 설정」에 끌 수 없는 룰 '$rname' 의 키가 있습니다 — 그 줄은 게이트에 읽히지 않으면서 구속 다이제스트에는 들어갑니다"
    done
    rkeys="$RULE_SETTING_TAB"
    while [ -n "$rkeys" ]; do
      rline=${rkeys%%"$nl"*}
      case "$rkeys" in *"$nl"*) rkeys=${rkeys#*"$nl"} ;; *) rkeys="" ;; esac
      rk=${rline%%"$tab"*}
      case "$rnames" in *"$nl$rk$nl"*) continue ;; esac
      warn_once 'rule-setting-unknown' \
        "「룰 설정」의 키 '$rk' 는 룰 카탈로그의 어느 룰과도 맞지 않습니다 — 그 줄은 아무 룰도 끄거나 켜지 않습니다"
    done
  fi

  pc_w0=${WARN_COUNT:-0}
  if [ "$pc_run" = 1 ]; then
  # 14 — `dev 식별자` on the target rows.
  #
  # HARD STOP ON A MALFORMED ELEMENT, and the direction is what makes it one: a
  # typo the checker passed over reads at runtime as "this target declared
  # nothing", and declaring nothing means the run BELIEVES a stage's `dev` claim
  # with nothing to compare it against. So the failure of a silent skip is
  # open-ended, while the failure of this refusal is one line in a manifest.
  # Absence of the field is not a violation — it is the default.
  local dv al reason e
  for al in $t_aliases; do
    target_field_into dv "$al" 'dev 식별자'
    [ -n "$dv" ] || continue
    local IFS_SAVE="$IFS"; IFS=','
    for e in $dv; do
      IFS="$IFS_SAVE"
      reason=$(manifest_id_element_reason dev "$e") || die "대상 '$al' 의 $reason"
      IFS=','
    done
    IFS="$IFS_SAVE"
  done

  # 15 — `배포트리거 식별자` on the target rows. Same hard stop for the same
  # reason; the extra arm is a WARNING rather than a refusal, because a branch
  # trigger on a target that cannot push is inert rather than wrong — and "not
  # checked" must not read the same as "checked and inert".
  for al in $t_aliases; do
    target_field_into dv "$al" '배포트리거 식별자'
    [ -n "$dv" ] || continue
    local has_branch=0
    local IFS_SAVE2="$IFS"; IFS=','
    for e in $dv; do
      IFS="$IFS_SAVE2"
      reason=$(manifest_id_element_reason deploy "$e") || die "대상 '$al' 의 $reason"
      case "$e" in branch:*) has_branch=1 ;; esac
      IFS=','
    done
    IFS="$IFS_SAVE2"
    if [ "$has_branch" = "1" ]; then
      local ct cti pushi
      target_field_into ct "$al" '절단점'
      cutpoint_index_into cti "$ct" 2>/dev/null || cti=""
      cutpoint_index_into pushi 'push' 2>/dev/null || pushi=""
      if [ -n "$cti" ] && [ -n "$pushi" ] && [ "$cti" -lt "$pushi" ]; then
        warn_once 'deploy-trigger-inert' \
          "대상 '$al' 의 절단점이 'push' 미만인데 branch 배포 트리거를 선언했습니다 — 그 값은 이 런에서 불활성입니다"
      fi
    fi
  done

  # 15b — `실행 준비` and `실행 복사` on the target rows. The gate runs the
  # preparation as words, with no shell, before every clause execution of the
  # target, and opens it only through a `사전 인가` row that names it whole; a
  # declaration no row can open, or one the matcher reads as a runner form,
  # would only stop every execution of the night, so it stops the kickoff here.
  local prep_raw prep why_p rel_seen
  for al in $t_aliases; do
    manifest_target_row_raw_into prep_raw "$al"
    case "$prep_raw" in
      *'| 실행 준비='*)
        prep=${prep_raw#*'| 실행 준비='}
        prep=${prep%%' | '*}
        why_p=$(manifest_prep_reason "$prep") || die "대상 '$al' 의 실행 준비 — $why_p"
        ;;
    esac
    case "$prep_raw" in *'| 실행 복사='*) ;; *) continue ;; esac
    # From the raw row: a `|` inside the value would otherwise end the field
    # where the reader splits it, and the rest would be read as nothing.
    dv=${prep_raw#*'| 실행 복사='}
    dv=${dv%%' | '*}
    dv="${dv%"${dv##*[![:space:]]}"}"
    case "$dv" in
      *'|'*) die "대상 '$al' 의 실행 복사 — '|' 가 있습니다" ;;
    esac
    rel_seen=''
    local IFS_SAVE3="$IFS"; IFS=','
    for e in $dv; do
      IFS="$IFS_SAVE3"
      e="${e#"${e%%[![:space:]]*}"}"; e="${e%"${e##*[![:space:]]}"}"
      reason=$(manifest_copy_element_reason "$e") || die "대상 '$al' 의 실행 복사 — $reason"
      case "$rel_seen" in
        *"
$e
"*) die "대상 '$al' 의 실행 복사 — 경로가 두 번 나옵니다: $e" ;;
      esac
      rel_seen="$rel_seen
$e
"
      IFS=','
    done
    IFS="$IFS_SAVE3"
  done

  # 15c — `확인 스크립트` rows, FORM ONLY. A row names a target that exists, a
  # path the target copies (one of its `실행 복사` elements, compared with a
  # leading `./` taken off) whose last component is `<name>.sh` with a name of
  # `A-Za-z0-9_.-` starting with a letter or digit, and a 64-hex lowercase
  # sha256; no (target, path) pair twice. Whether the file exists or is
  # tracked is not read here: this check runs on every gate entry, and a
  # frozen manifest must not start failing at night on a file fact. The
  # kickoff's `--probe-check` reads those facts.
  local vs_rows vs_row vs_al vs_p vs_h vs_np vs_seen='' vs_cp vs_e vs_ok
  manifest_rows_into vs_rows VS manifest_verify_script_rows
  if [ -n "$vs_rows" ]; then
    while IFS= read -r vs_row; do
      [ -n "$vs_row" ] || continue
      grep -qE '^- `확인 스크립트` \| 대상=[^ |]+ \| 경로=[^ |]+ \| sha256=[^ |]+$' <<<"$vs_row" \
        || die "「확인 스크립트」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`확인 스크립트\` | 대상=<별칭> | 경로=<레포 기준 상대 경로> | sha256=<64자리 소문자 16진>\` 입니다: $vs_row"
      manifest_row_fields_into vs_al "$vs_row" '대상'; vs_al=${vs_al%%
*}
      manifest_row_fields_into vs_p "$vs_row" '경로'; vs_p=${vs_p%%
*}
      manifest_row_fields_into vs_h "$vs_row" 'sha256'; vs_h=${vs_h%%
*}
      case " $(target_aliases | tr '\n' ' ') " in
        *" $vs_al "*) ;;
        *) die "「확인 스크립트」 행의 대상 '$vs_al' 은 선언된 대상이 아닙니다: $vs_row" ;;
      esac
      reason=$(manifest_copy_element_reason "$vs_p") || die "「확인 스크립트」 행의 경로 — $reason"
      vs_np=${vs_p#./}
      printf '%s' "${vs_np##*/}" | LC_ALL=C grep -qE '^[A-Za-z0-9][A-Za-z0-9_.-]*\.sh$' \
        || die "「확인 스크립트」 행의 경로의 마지막 구성 요소는 영문자나 숫자로 시작하고 A-Za-z0-9_.- 만 쓴 <이름>.sh 입니다: $vs_p"
      printf '%s' "$vs_h" | LC_ALL=C grep -qE '^[0-9a-f]{64}$' \
        || die "「확인 스크립트」 행의 sha256 은 64자리 소문자 16진입니다: $vs_row"
      vs_cp=$(target_field "$vs_al" '실행 복사' 2>/dev/null || true)
      vs_ok=0
      local IFS_SAVE4="$IFS"; IFS=','
      for vs_e in $vs_cp; do
        vs_e="${vs_e#"${vs_e%%[![:space:]]*}"}"; vs_e="${vs_e%"${vs_e##*[![:space:]]}"}"
        [ "${vs_e#./}" = "$vs_np" ] && vs_ok=1
      done
      IFS="$IFS_SAVE4"
      [ "$vs_ok" = "1" ] || die "「확인 스크립트」 행의 경로 $vs_p 가 대상 '$vs_al' 의 실행 복사 원소가 아닙니다"
      case "$vs_seen" in
        *"
${vs_al}	${vs_np}
"*) die "「확인 스크립트」 행이 같은 대상 '$vs_al' 의 경로 $vs_np 를 두 번 적었습니다" ;;
      esac
      vs_seen="${vs_seen}
${vs_al}	${vs_np}
"
    done <<<"$vs_rows"
  fi

  # 16 — the design scope and the rows only a run ending at the split may carry.
  #
  # THE GRAPH OF A RUN ENDING AT THE SPLIT IS FIXED — a base run and a
  # ticket-delivery run alike — so it is checked as a shape rather than read as
  # a plan: design, then the audit depending on it, then the split depending on
  # both, and nothing after. The split publishes to a tracker and cannot be
  # undone, so a graph that let anything else run first — or after — is refused
  # here, while a person can still fix it. The one `베이스 발행` row is the only
  # carrier of "publish, and where"; its target is checked against the tracker
  # it names. Any other run carries neither a split step nor that row, so
  # neither can come into force by accident. A plan frozen before the fields
  # existed has no keys and reads `single` and `slices`.
  local bp_rows bp_n bp_trk bp_tgt bp_org_seg bp_org bp_ok sr_word
  # The plan block's fields are parsed once here, in this shell, so the readers
  # below and the subshells after them share the parse.
  manifest_plan_memo_load || true
  local m_deliv m_scope
  manifest_rows_into bp_rows BP manifest_base_publish_rows
  lines_nonempty_count_into bp_n "$bp_rows"
  manifest_design_delivery_into m_deliv
  manifest_design_scope_into m_scope
  if [ "$m_deliv" = "tickets" ] && [ "$m_scope" = "base" ]; then
    die "design_delivery 가 tickets 인데 design_scope 가 base 입니다 — 티켓 배달의 범위는 single 입니다"
  fi
  if [ "$m_scope" = "base" ] || [ "$m_deliv" = "tickets" ]; then
    if [ "$m_scope" = "base" ]; then
      sr_word="design_scope 가 base"
    else
      sr_word="design_delivery 가 tickets"
    fi
    [ "$(manifest_plan_field '.design_required')" = "true" ] \
      || die "$sr_word 인데 design_required 가 true 가 아닙니다"
    [ "$(manifest_plan_field '.design_tier')" = "team-4" ] \
      || die "$sr_word 인데 design_tier 가 team-4 가 아닙니다"
    manifest_plan_json | jq -e '
      [.steps[]? | if type == "object" then . else {skill: .} end] as $s
      | ($s | length) == 3
      and $s[0].skill == "design" and (($s[0].depends_on // []) | length) == 0
      and $s[1].skill == "design-audit" and (($s[1].depends_on // []) == [$s[0].id])
      and $s[2].skill == "split"
      and (($s[2].depends_on // []) | sort) == ([$s[0].id, $s[1].id] | sort)
      and ([$s[].id] | unique | length) == 3
    ' >/dev/null 2>&1 \
      || die "$sr_word 인 런의 단계 그래프는 design → design-audit(설계에 의존) → split(설계·감사에 의존) 세 단계뿐이어야 합니다"
    [ "$bp_n" = "1" ] || die "$sr_word 인데 「베이스 발행」 행이 ${bp_n}개입니다 — 정확히 하나여야 합니다"
    # The optional ` | 원 티켓=<task id>` names the ClickUp ticket the base splits
    # off; it follows the target, and only on a clickup row.
    bp_trk=$(printf '%s' "$bp_rows" | sed -n 's/^- `베이스 발행` | 트래커=\([^ |]*\) | 대상=\([^ ]*\)\( | 원 티켓=[^ ]*\)\{0,1\}$/\1/p')
    bp_tgt=$(printf '%s' "$bp_rows" | sed -n 's/^- `베이스 발행` | 트래커=\([^ |]*\) | 대상=\([^ ]*\)\( | 원 티켓=[^ ]*\)\{0,1\}$/\2/p')
    bp_org_seg=$(printf '%s' "$bp_rows" | sed -n 's/^- `베이스 발행` | 트래커=[^ |]* | 대상=[^ ]*\( | 원 티켓=[^ ]*\)$/\1/p')
    if [ -n "$bp_org_seg" ]; then
      bp_org=${bp_org_seg# | 원 티켓=}
      [ "$bp_trk" = "clickup" ] || die "「베이스 발행」 행의 원 티켓 은 clickup 행에만 둡니다 (트래커=$bp_trk)"
      case "$bp_org" in ''|*[!A-Za-z0-9_-]*) bp_trk= ;; esac
    fi
    case "$bp_trk" in
      github)
        bp_ok=0
        for al in $(target_aliases); do
          [ "$(target_field "$al" '원격 슬러그')" = "$bp_tgt" ] && bp_ok=1
        done
        [ "$bp_ok" = "1" ] || die "「베이스 발행」 행의 github 대상이 선언된 대상의 원격 슬러그가 아닙니다: $bp_tgt" ;;
      clickup)
        [ -n "$bp_tgt" ] && [ "$bp_tgt" != "-" ] || die "「베이스 발행」 행의 clickup 대상(목록 id)이 비었습니다" ;;
      없음)
        [ "$bp_tgt" = "-" ] || die "「베이스 발행」 행의 트래커가 없음인데 대상이 - 가 아닙니다: $bp_tgt" ;;
      *)
        die "「베이스 발행」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`베이스 발행\` | 트래커=<github|clickup|없음> | 대상=<값>[ | 원 티켓=<task id>]\` 입니다 (원 티켓 은 clickup 행에만, 영문·숫자·_·- 로)" ;;
    esac
  else
    local has_split
    if manifest_plan_q_into has_split split; then
      [ "$has_split" = true ]
    else
      manifest_plan_json | jq -e '[.steps[]? | if type == "object" then .skill else . end] | index("split") != null' >/dev/null 2>&1
    fi && die "design_scope 가 base 가 아닌데 실행 계획에 split 단계가 있습니다"
    [ "$bp_n" = "0" ] || die "design_scope 가 base 가 아닌데 「베이스 발행」 행이 있습니다"
  fi
  # 16b — the visual step's place in the graph. The night's screens are
  # generated from the document the audit settled, and every implementation
  # waits for them, so a plan that puts the visual step anywhere else is
  # refused while a person can still fix it: more than one visual step (which
  # sidecar would each write?), a visual step that does not depend on the audit
  # step — on the design step when the plan has no audit — and an implement
  # step that does not depend on the visual step.
  local vs_n vs_why
  manifest_plan_q_into vs_n visual \
    || vs_n=$(manifest_plan_json 2>/dev/null \
           | jq -r '[.steps[]? | select(type == "object" and .skill == "visual")] | length' 2>/dev/null || true)
  if [ "${vs_n:-0}" -gt 1 ]; then
    die "실행 계획에 skill 이 visual 인 단계가 ${vs_n}개입니다 — 시각 단계는 많아야 하나입니다"
  fi
  if [ "${vs_n:-0}" = "1" ]; then
    vs_why=$(manifest_plan_json | jq -r '
      [.steps[]? | select(type == "object")] as $s
      | ($s | map(select(.skill == "visual")) | .[0]) as $v
      | ($s | map(select(.skill == "design-audit")) | map(.id)) as $a
      | ($s | map(select(.skill == "design")) | map(.id)) as $d
      | (if ($a | length) > 0 then $a elif ($d | length) > 0 then $d else [] end) as $need
      | if ($need | length) > 0 and ((($v.depends_on // []) | map(select(. as $x | $need | index($x))) | length) == 0)
        then "시각 단계 \($v.id) 의 depends_on 이 \(if ($a | length) > 0 then "감사" else "설계" end) 단계(\($need | join(", ")))를 담지 않습니다"
        else ([$s[] | select(.skill == "implement") | select(((.depends_on // []) | index($v.id)) == null) | .id] as $free
              | if ($free | length) > 0 then "구현 단계 \($free | join(", ")) 이 시각 단계 \($v.id) 에 기대지 않습니다" else "" end)
        end' 2>/dev/null || printf '시각 단계를 읽을 수 없습니다')
    [ -z "$vs_why" ] || die "실행 계획의 시각 단계 그래프가 어긋났습니다 — ${vs_why}"
  fi
  # 16c — the visual publish step's place in the graph. It publishes the screens
  # the visual step generated, so it exists only beside a visual step and after
  # it, and it is the run-scope step the gate keys as `S2P`. It is optional — a
  # plan with a visual step and no publish step is the plan every run wrote
  # before it existed — and no implementation waits for it: the screens a slice
  # implements wait for the approval the gate reads, not for this step.
  local vp_n vp_why
  manifest_plan_q_into vp_n visual-publish \
    || vp_n=$(manifest_plan_json 2>/dev/null \
           | jq -r '[.steps[]? | select(type == "object" and .skill == "visual-publish")] | length' 2>/dev/null || true)
  if [ "${vp_n:-0}" -gt 1 ]; then
    die "실행 계획에 skill 이 visual-publish 인 단계가 ${vp_n}개입니다 — 시각 발행 단계는 많아야 하나입니다"
  fi
  if [ "${vp_n:-0}" = "1" ]; then
    vp_why=$(manifest_plan_json | jq -r '
      [.steps[]? | select(type == "object")] as $s
      | ($s | map(select(.skill == "visual-publish")) | .[0]) as $p
      | ($s | map(select(.skill == "visual")) | map(.id)) as $v
      | if $p.id != "S2P" then "시각 발행 단계의 id 가 S2P 가 아닙니다 (\($p.id))"
        elif ($v | length) == 0 then "시각 발행 단계 S2P 가 있는데 시각 단계가 없습니다"
        elif ((($p.depends_on // []) | map(select(. as $x | $v | index($x))) | length) == 0)
        then "시각 발행 단계 S2P 의 depends_on 이 시각 단계(\($v | join(", ")))를 담지 않습니다"
        else ([$s[] | select(.skill == "implement") | select(((.depends_on // []) | index("S2P")) != null) | .id] as $lean
              | if ($lean | length) > 0 then "구현 단계 \($lean | join(", ")) 이 시각 발행 단계 S2P 에 기댑니다 — 구현은 발행 단계에 기대지 않습니다" else "" end)
        end' 2>/dev/null || printf '시각 발행 단계를 읽을 수 없습니다')
    [ -z "$vp_why" ] || die "실행 계획의 시각 발행 단계 그래프가 어긋났습니다 — ${vp_why}"
  fi
  # `베이스 설계` binds a child run to its base. Its form is checked here; the
  # file it names is the child's design stage's to read.
  # Comparing the file's bytes here would kill every gate entry of a child run
  # the moment its base is revised, and the design stage's own re-measurement
  # could then never be reached.
  local bd_rows bd_n
  manifest_rows_into bd_rows BD manifest_base_design_rows
  lines_nonempty_count_into bd_n "$bd_rows"
  [ "${bd_n:-0}" -le 1 ] || die "「베이스 설계」 행이 ${bd_n}개입니다 — 많아야 하나입니다"
  # A here-string, not a pipe: `grep -q` stops at its match, and under pipefail
  # the writer's SIGPIPE would turn a well-formed row into a refusal.
  if [ "${bd_n:-0}" = "1" ]; then
    grep -qE '^- `베이스 설계` \| 문서=docs/[^ |]+\.md \| sha256=[0-9a-f]{64} \| 티켓=T[0-9]+$' <<<"$bd_rows" \
      || die "「베이스 설계」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`베이스 설계\` | 문서=docs/<slug>.md | sha256=<hex> | 티켓=T<n>\` 입니다"
  fi
  # 16d — what a ticket-delivery run fixes beyond its plan fields. The upper run
  # makes a document and tickets, so every target stops at the commit, and a
  # `베이스 설계` row would make it a child run, which never delivers tickets of
  # its own. Only `tickets` reaches this: a base run's rows are not touched.
  if [ "$m_deliv" = "tickets" ]; then
    [ "${bd_n:-0}" = "0" ] || die "design_delivery 가 tickets 인데 「베이스 설계」 행이 있습니다 — 하위 런은 티켓 배달을 고르지 않습니다"
    local td_al
    for td_al in $(target_aliases); do
      [ "$(target_field "$td_al" '절단점')" = "커밋" ] \
        || die "design_delivery 가 tickets 인데 대상 $td_al 의 절단점이 커밋이 아닙니다"
    done
  fi
  # 16e — `출처 티켓` rows, FORM ONLY. Each names an issue or an original ticket a
  # pull request of this run links to; a run may carry several, or none.
  local st_rows st_row
  manifest_rows_into st_rows ST manifest_source_ticket_rows
  if [ -n "$st_rows" ]; then
    while IFS= read -r st_row; do
      grep -qE '^- `출처 티켓` \| 트래커=(github \| 참조=[^ |/#]+/[^ |/#]+#[0-9]+|clickup \| 참조=https?://[^ |]+)$' <<<"$st_row" \
        || die "「출처 티켓」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`출처 티켓\` | 트래커=github | 참조=<owner>/<name>#<N>\` 또는 \`- \`출처 티켓\` | 트래커=clickup | 참조=<URL>\` 입니다: $st_row"
    done <<<"$st_rows"
  fi
  # 17 — `세그먼트 입양` rows, FORM ONLY. A row hands this run a segment an
  # earlier run cut: its branch, its worktree and its pull request. Whether that
  # worktree exists, carries the branch, and is free of the earlier run is
  # checked when the segment is planned, not here — this conjunction runs on
  # every gate entry, and once the merged segment's worktree is torn down every
  # entry would die on it.
  #
  # `출처 런=-` is a segment no run cut: a person made the branch and opened the
  # pull request in an interactive session. There is no earlier ledger to read,
  # so the planning act checks only the tree and the branch. The worktree still
  # carries the reserved infix — the kickoff moves a person's tree under it.
  #
  # A run id comes in two spellings, `YYYYMMDD-xxxxxxxx` and
  # `YYYY-MM-DD-xxxxxxxx`, and the earlier run's ledger, run directory and
  # segment branch carry whichever it was given, so `출처 런` takes both.
  local ad_row ad_seg ad_wt ad_src ad_segs=" " ad_rows
  manifest_rows_into ad_rows AD manifest_adoption_rows
  while IFS= read -r ad_row; do
    [ -n "$ad_row" ] || continue
    # A here-string, not a pipe, for the reason the `베이스 설계` check gives.
    grep -qE '^- `세그먼트 입양` \| 세그먼트=[A-Za-z0-9_.-]+ \| 브랜치=[^ |]+ \| 워크트리=/[^|]*[^ |] \| 출처 런=([0-9]{8}-[0-9a-f]{8}|[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9a-f]{8}|-) \| PR=([0-9]+|-)$' <<<"$ad_row" \
      || die "「세그먼트 입양」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`세그먼트 입양\` | 세그먼트=<id> | 브랜치=<브랜치> | 워크트리=<절대 경로> | 출처 런=<런 id 또는 -> | PR=<번호 또는 ->\` 입니다: $ad_row"
    ad_seg=$(manifest_row_fields "$ad_row" '세그먼트')
    ad_wt=$(manifest_row_fields "$ad_row" '워크트리')
    ad_src=$(manifest_row_fields "$ad_row" '출처 런')
    # `PR=-` is a segment an earlier run cut and stopped before its pull
    # request: its evidence is that run's ledger, so a branch no run cut has none.
    if [ "$ad_src" = "-" ] && [ "$(manifest_row_fields "$ad_row" 'PR')" = "-" ]; then
      die "「세그먼트 입양」 행이 출처 런=- 와 PR=- 를 함께 적었습니다 — 런 밖 브랜치는 열린 PR 번호가 있어야 입양합니다: $ad_row"
    fi
    case "$ad_wt" in
      *'"'*|*'\'*|*[[:cntrl:]]*) die "「세그먼트 입양」 행의 워크트리에 큰따옴표·역슬래시·제어 문자가 있습니다: $ad_wt" ;;
      *"$WORKTREE_INFIX"*) : ;;
      *) die "「세그먼트 입양」 행의 워크트리에 예약 인픽스 ${WORKTREE_INFIX} 가 없습니다 — 철거 가드가 그 인픽스를 요구합니다: $ad_wt" ;;
    esac
    [ "$ad_src" != "$RUN_ID" ] || die "「세그먼트 입양」 행의 출처 런이 이 런 자신입니다: $ad_src"
    case "$ad_segs" in
      *" $ad_seg "*) die "「세그먼트 입양」 행이 세그먼트 ${ad_seg} 에 둘 이상입니다" ;;
    esac
    ad_segs="$ad_segs$ad_seg "
  done <<EOF
$ad_rows
EOF
  # 17a — `머지 입양` rows, FORM ONLY. A row hands this run a pull request a
  # person merged outside it, for a post-merge review: the merge commit and the
  # pull request head the kickoff read from GitHub. Whether the remote still
  # says so, whether the merge sits on the base's first-parent line and whether
  # the head object can be fetched are the planning act's to check — this
  # conjunction runs on every gate entry and reads nothing from disk or remote.
  #
  # The row's target must have a cutpoint of `머지`, `배포` or `머지후착수`: a
  # fix the review after the merge asks for has to land on the base before the
  # segment ends, and a target that stops below the merge would close the
  # segment with the defect still on the base.
  #
  # The rows are counted per kind: two `머지 입양` rows on one segment are
  # refused, and a `머지 입양` row beside a `세그먼트 입양` row of the same
  # segment is the pair a re-kickoff writes for a fix branch with an open pull
  # request. Which target the paired adoption row's worktree belongs to is not
  # compared here: that needs the worktree's common git directory, read by the
  # planning act.
  local md_row md_seg md_t md_src md_ceil md_cut md_segs=" " md_rows
  manifest_rows_into md_rows MD manifest_merge_adoption_rows
  while IFS= read -r md_row; do
    [ -n "$md_row" ] || continue
    grep -qE '^- `머지 입양` \| 세그먼트=[A-Za-z0-9_.-]+ \| 대상=[^ |]+ \| PR=[1-9][0-9]* \| 머지 커밋=[0-9a-f]{40} \| PR 헤드=[0-9a-f]{40} \| 출처 런=([0-9]{8}-[0-9a-f]{8}|[0-9]{4}-[0-9]{2}-[0-9]{2}-[0-9a-f]{8}|-)$' <<<"$md_row" \
      || die "「머지 입양」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`머지 입양\` | 세그먼트=<id> | 대상=<별칭> | PR=<번호> | 머지 커밋=<40hex> | PR 헤드=<40hex> | 출처 런=<런 id 또는 ->\` 입니다: $md_row"
    md_seg=$(manifest_row_fields "$md_row" '세그먼트')
    md_t=$(manifest_row_fields "$md_row" '대상')
    md_src=$(manifest_row_fields "$md_row" '출처 런')
    case " $(target_aliases | tr '\n' ' ') " in
      *" $md_t "*) : ;;
      *) die "「머지 입양」 행의 대상 '${md_t}' 이 선언된 대상이 아닙니다: $md_row" ;;
    esac
    [ "$md_src" != "$RUN_ID" ] || die "「머지 입양」 행의 출처 런이 이 런 자신입니다: $md_src"
    md_ceil=$(target_field "$md_t" '리뷰 정책 상한')
    [ "$md_ceil" != "리뷰없음" ] \
      || die "「머지 입양」 행의 대상 '${md_t}' 의 리뷰 정책 상한이 「리뷰없음」입니다 — 입양 세그먼트는 선리뷰후머지로 풀리므로 그 대상에는 둘 수 없습니다: $md_row"
    md_cut=$(target_field "$md_t" '절단점')
    md_cut=$(cutpoint_token "$md_cut" 2>/dev/null) || md_cut=''
    case "$md_cut" in
      머지|배포|머지후착수) : ;;
      *) die "「머지 입양」 행의 대상 '${md_t}' 의 절단점이 「$(target_field "$md_t" '절단점')」입니다 — 머지 입양은 절단점이 「머지」·「배포」·「머지후착수」 인 대상에만 둡니다(사후 리뷰가 찾은 결함의 수정이 베이스에 착지해야 세그먼트가 끝납니다): $md_row" ;;
    esac
    case "$md_segs" in
      *" $md_seg "*) die "「머지 입양」 행이 세그먼트 ${md_seg} 에 둘 이상입니다" ;;
    esac
    md_segs="$md_segs$md_seg "
  done <<EOF
$md_rows
EOF
  if [ "$md_segs" != " " ]; then
    [ -z "$(manifest_review_pr_rows)" ] \
      || die "「머지 입양」 행과 「리뷰 PR」 행이 한 매니페스트에 함께 있습니다 — 리뷰어 계획에는 머지 입양을 둘 수 없습니다"
    [ "$b_owner" = "(없음)" ] \
      || die "설계 문서가 있는 런에 「머지 입양」 행이 있습니다 — 머지 입양은 설계 문서 없는 계획에서만 받습니다"
  fi
  # 17b — adoption rows on a manifest with no design document. There the
  # routing shift plans one segment per implementation step an adoption row
  # names, bound to the target whose common git directory the row's worktree
  # shares (a `머지 입양` row: the target its `대상` names), and at most one
  # more for an implementation step no row names, on the home target. So every
  # row must name one of the plan's implementation steps, and with any row
  # present at most one step may be left without one — a second would be
  # planned nowhere. Both kinds count, and a segment two rows of different
  # kinds name counts once. A manifest without adoption rows keeps the old
  # reading: the first implementation step, on the home target.
  local any_segs="$ad_segs"
  for md_seg in $md_segs; do
    case "$any_segs" in *" $md_seg "*) : ;; *) any_segs="$any_segs$md_seg " ;; esac
  done
  if [ "$any_segs" != " " ] && [ "$b_owner" = "(없음)" ]; then
    local impl_ids impl_id impl_free=0
    impl_ids=" $(manifest_plan_json | jq -r '[.steps[]? | select(type == "object" and .skill == "implement") | .id] | join(" ")' 2>/dev/null || true) "
    for ad_seg in $ad_segs; do
      case "$impl_ids" in
        *" $ad_seg "*) : ;;
        *) die "「세그먼트 입양」 행의 세그먼트 ${ad_seg} 가 설계 문서 없는 계획의 구현 단계 id 가 아닙니다 — 구현 단계:${impl_ids}" ;;
      esac
    done
    for md_seg in $md_segs; do
      case "$impl_ids" in
        *" $md_seg "*) : ;;
        *) die "「머지 입양」 행의 세그먼트 ${md_seg} 가 설계 문서 없는 계획의 구현 단계 id 가 아닙니다 — 구현 단계:${impl_ids}" ;;
      esac
    done
    for impl_id in $impl_ids; do
      case "$any_segs" in *" $impl_id "*) : ;; *) impl_free=$((impl_free + 1)) ;; esac
    done
    [ "$impl_free" -le 1 ] \
      || die "설계 문서 없는 계획에 입양 행이 있는데 입양 행 없는 구현 단계가 ${impl_free}개입니다 — 많아야 하나입니다"
  fi
  fi
  [ "${WARN_COUNT:-0}" = "$pc_w0" ] || pc_quiet=0
  # 17d — `강제 표면 승인` rows. Each is a person's approval, taken at kickoff,
  # of one enforcement-surface path's bytes on an adopted branch: the
  # merge-time provenance check lets the path through when the branch and the
  # base still hold the row's two entries. Checked here: the form (an entry is
  # `<6-digit mode> <40-hex oid>` or `없음`, and the path carries no `|`, tab,
  # newline or other control character and no leading or trailing space — the
  # gate refuses to approve such a path, and the ledger writer would rewrite
  # its `|`), the class the classifier gives the path now, one row per
  # (segment, path), and an adoption row of the same segment and branch. The
  # classifier is a program outside the manifest, so this runs on every call,
  # and a manifest that carries such a row offers no verdict to the cache.
  local sa_rows sa_row sa_seg sa_br sa_p sa_cls sa_keys=$'\n' sa_paths=() sa_out sa_rc=0
  manifest_rows_into sa_rows SA manifest_surface_approval_rows
  [ -z "$sa_rows" ] || pc_quiet=0
  if [ -n "$sa_rows" ]; then
    while IFS= read -r sa_row; do
      [ -n "$sa_row" ] || continue
      grep -qE '^- `강제 표면 승인` \| 세그먼트=[A-Za-z0-9_.-]+ \| 브랜치=[^ |]+ \| 경로=[^ |]([^|]*[^ |])? \| 분류=(프로젝트설정|트랜스크립트|규칙카탈로그|지침파일) \| 베이스 항목=([0-7]{6} [0-9a-f]{40}|없음) \| 승인 항목=([0-7]{6} [0-9a-f]{40}|없음) \| 근거=[^ |]([^|]*[^ |])?$' <<<"$sa_row" \
        || die "「강제 표면 승인」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`강제 표면 승인\` | 세그먼트=<id> | 브랜치=<브랜치> | 경로=<경로> | 분류=<분류> | 베이스 항목=<mode oid|없음> | 승인 항목=<mode oid|없음> | 근거=<근거>\` 입니다: $sa_row"
      sa_seg=$(manifest_row_fields "$sa_row" '세그먼트')
      sa_br=$(manifest_row_fields "$sa_row" '브랜치')
      sa_p=$(manifest_row_fields "$sa_row" '경로')
      case "$sa_p" in
        *[[:cntrl:]]*) die "「강제 표면 승인」 행의 경로에 제어 문자가 있습니다 — 승인할 수 없는 경로입니다: $sa_row" ;;
      esac
      case "$sa_keys" in
        *$'\n'"$sa_seg"$'\t'"$sa_p"$'\n'*) die "「강제 표면 승인」 행이 세그먼트 ${sa_seg} 의 경로 ${sa_p} 에 둘 이상입니다" ;;
      esac
      sa_keys="$sa_keys$sa_seg"$'\t'"$sa_p"$'\n'
      [ -n "$( { manifest_adoption_rows | grep -F "| 세그먼트=$sa_seg | 브랜치=$sa_br | " || true; } )" ] \
        || die "「강제 표면 승인」 행의 세그먼트 ${sa_seg}·브랜치 ${sa_br} 에 맞는 「세그먼트 입양」 행이 없습니다: $sa_row"
      sa_paths+=("$sa_p")
    done <<<"$sa_rows"
    # ONE CLASSIFIER CALL FOR EVERY ROW, and a classifier that cannot be read
    # refuses the manifest: a class nobody measured would let a row name the
    # wrong class and still pass.
    sa_out=$(bash "$ORCH_DIR/enforcement-surface-screen.sh" -- "${sa_paths[@]}" 2>&1) || sa_rc=$?
    [ "$sa_rc" = 0 ] \
      || die "「강제 표면 승인」 행의 분류를 분류기로 잴 수 없습니다(종료 코드 ${sa_rc}) — 승인 행이 있는 매니페스트를 받지 않습니다: $sa_out"
    while IFS= read -r sa_row; do
      [ -n "$sa_row" ] || continue
      sa_p=$(manifest_row_fields "$sa_row" '경로')
      sa_cls=$(manifest_row_fields "$sa_row" '분류')
      grep -qxF -- "$sa_p"$'\t'"$sa_cls" <<<"$sa_out" \
        || die "「강제 표면 승인」 행의 분류 ${sa_cls} 가 경로 ${sa_p} 의 지금 분류기 판정과 다릅니다: $sa_row"
    done <<<"$sa_rows"
  fi
  pc_w0=${WARN_COUNT:-0}
  if [ "$pc_run" = 1 ]; then
  # 17c — the four reviewer rows. `리뷰 PR` names one pull request a reviewer
  # run reviews, on a declared target whose remote slug is the pull request's
  # repository; the row's segment ids are `P1`, `P2`, … in row order. The other
  # three are at most one each. Whether the wording file still hashes to its
  # row is the posting act's to check, not this conjunction's: the file sits
  # under `docs/`, and this runs on every gate entry.
  local vp_row vp_k=0 vp_t vp_slug vp_n vg_n vd_n vf_n vp_rows vg_rows vd_rows vf_rows
  manifest_rows_into vp_rows VP manifest_review_pr_rows
  while IFS= read -r vp_row; do
    [ -n "$vp_row" ] || continue
    vp_k=$((vp_k + 1))
    grep -qE '^- `리뷰 PR` \| 세그먼트=P[1-9][0-9]* \| 대상=[^ |]+ \| PR=[1-9][0-9]* \| 작성자=[^ |]+ \| 드래프트=(예|아니오) \| 베이스=[^ |]+$' <<<"$vp_row" \
      || die "「리뷰 PR」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`리뷰 PR\` | 세그먼트=P<k> | 대상=<별칭> | PR=<번호> | 작성자=<login> | 드래프트=예|아니오 | 베이스=<브랜치>\` 입니다: $vp_row"
    [ "$(manifest_row_fields "$vp_row" '세그먼트')" = "P$vp_k" ] \
      || die "「리뷰 PR」 행의 세그먼트가 행 순서 P${vp_k} 가 아닙니다: $vp_row"
    vp_t=$(manifest_row_fields "$vp_row" '대상')
    vp_slug=$(target_field "$vp_t" '원격 슬러그')
    [ -n "$vp_slug" ] \
      || die "「리뷰 PR」 행의 대상 '${vp_t}' 이 원격 슬러그를 가진 대상 행이 아닙니다 — PR 의 레포가 그 대상의 원격 슬러그여야 합니다: $vp_row"
  done <<EOF
$vp_rows
EOF
  manifest_rows_into vg_rows VG manifest_review_post_rows
  manifest_rows_into vd_rows VD manifest_review_depth_rows
  manifest_rows_into vf_rows VF manifest_review_format_rows
  lines_nonempty_count_into vg_n "$vg_rows"
  lines_nonempty_count_into vd_n "$vd_rows"
  lines_nonempty_count_into vf_n "$vf_rows"
  for vp_n in "리뷰 게시:${vg_n:-0}" "리뷰 깊이:${vd_n:-0}" "리뷰 문면:${vf_n:-0}"; do
    [ "${vp_n##*:}" -le 1 ] || die "「${vp_n%%:*}」 행이 ${vp_n##*:}개입니다 — 많아야 하나입니다"
  done
  if [ "${vg_n:-0}" = 1 ]; then
    grep -qE '^- `리뷰 게시` \| 방식=(보류|직접) \| 의사표시=(허용|낮춤) \| 계정=[^ |]+$' <<<"$(manifest_review_post_rows)" \
      || die "「리뷰 게시」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`리뷰 게시\` | 방식=보류|직접 | 의사표시=허용|낮춤 | 계정=<login>\` 입니다"
  fi
  if [ "${vd_n:-0}" = 1 ]; then
    grep -qE '^- `리뷰 깊이` \| 깊이=(전체|가벼움)$' <<<"$(manifest_review_depth_rows)" \
      || die "「리뷰 깊이」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`리뷰 깊이\` | 깊이=전체|가벼움\` 입니다"
  fi
  if [ "${vf_n:-0}" = 1 ]; then
    grep -qE '^- `리뷰 문면` \| 파일=docs/pipeline-run/[^ |]+\.review-format\.md \| sha256=[0-9a-f]{64} \| 원천=(기본|킥오프)$' <<<"$(manifest_review_format_rows)" \
      || die "「리뷰 문면」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`리뷰 문면\` | 파일=docs/pipeline-run/<run id>.review-format.md | sha256=<hex> | 원천=기본|킥오프\` 입니다"
  fi
  # 18 — `선행 착지` rows: a predecessor slice that landed outside every run
  # ledger, as a person confirmed it at kickoff. Its form and the uniqueness of
  # its slice are checked here; whether the slice is declared, whether the slug is the slice's
  # `레포` and whether the commit is on that repository's base branch are the
  # planning act's to check, against the frozen document and the remote.
  local pl_rows pl_row pl_ids="" pl_id
  manifest_rows_into pl_rows PL manifest_predecessor_landing_rows
  while IFS= read -r pl_row; do
    [ -n "$pl_row" ] || continue
    grep -qE '^- `선행 착지` \| 슬라이스=[A-Za-z0-9_.-]+ \| 원격 슬러그=[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+ \| 머지 커밋=[0-9a-f]{40}$' <<<"$pl_row" \
      || die "「선행 착지」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`선행 착지\` | 슬라이스=<id> | 원격 슬러그=<owner>/<name> | 머지 커밋=<40자리 hex>\` 입니다: $pl_row"
    pl_id=$(printf '%s' "$pl_row" | sed -n 's/.*| 슬라이스=\([^ |]*\) |.*/\1/p')
    case " $pl_ids " in
      *" $pl_id "*) die "「선행 착지」 행이 슬라이스 ${pl_id} 에 둘 이상입니다 — 슬라이스마다 많아야 하나입니다" ;;
    esac
    pl_ids="$pl_ids $pl_id"
  done <<EOF
$pl_rows
EOF

  # 19 — the `재킥오프` row, the person's consent, at kickoff, that a run which
  # ends may be followed by a successor. It is in the binding set, so a row that
  # changed after freezing already fails the digest above; what is checked here
  # is the FORM, because a malformed row would otherwise be frozen as it is and
  # read by every later consumer with its own guess at what it meant. It is at
  # most one row: two consent rows with different ceilings leave no single
  # answer to read.
  local rk_rows rk_row rk_n=0
  manifest_rows_into rk_rows RK manifest_rekick_rows
  while IFS= read -r rk_row; do
    [ -n "$rk_row" ] || continue
    rk_n=$((rk_n + 1))
    grep -qE '^- `재킥오프` \| 연쇄 상한=[1-9][0-9]* \| 길이=P([0-9]+D)?(T([0-9]+H)?([0-9]+M)?([0-9]+S)?)? \| 사유=[^|]*[^ |]$' <<<"$rk_row" \
      || die "「재킥오프」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`재킥오프\` | 연쇄 상한=<양의 정수> | 길이=<ISO 8601 기간> | 사유=<한 줄>\` 입니다: $rk_row"
    # The pattern admits `P` and `PT`, which are no length at all; the
    # resolver's own reader is the one that refuses them.
    dr_duration_seconds "$(manifest_row_fields "$rk_row" '길이')" >/dev/null \
      || die "「재킥오프」 행의 길이가 ISO 8601 기간으로 읽히지 않습니다: $rk_row"
  done <<EOF
$rk_rows
EOF
  [ "$rk_n" -le 1 ] || die "「재킥오프」 행이 ${rk_n}개입니다 — 많아야 하나입니다"

  # 20 — `플러그인 허용` rows: a user plugin a person accepted at kickoff to turn
  # on in this run's stages. The gate renders every stage's `enabledPlugins`
  # from them, so the form is checked here and not guessed at by the renderer.
  # One row per key: a second row adds nothing and leaves two reasons for one
  # decision. `@inline` and `@builtin` are refused — those are the pipeline's
  # own `--plugin-dir` copy and the harness's plugins, which no row turns on.
  local pa_rows pa_row pa_key pa_keys=" "
  manifest_rows_into pa_rows PA manifest_plugin_allow_rows
  while IFS= read -r pa_row; do
    [ -n "$pa_row" ] || continue
    grep -qE '^- `플러그인 허용` \| 플러그인=[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+ \| 사유=[^|]*[^ |]$' <<<"$pa_row" \
      || die "「플러그인 허용」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`플러그인 허용\` | 플러그인=<이름@마켓> | 사유=<한 줄>\` 입니다: $pa_row"
    pa_key=$(printf '%s' "$pa_row" | sed -n 's/^- `플러그인 허용` | 플러그인=\([^ |]*\) |.*/\1/p')
    case "$pa_key" in
      *@inline|*@builtin) die "「플러그인 허용」 행이 ${pa_key} 를 켭니다 — @inline·@builtin 키는 허용 행으로 다루지 않습니다: $pa_row" ;;
    esac
    case "$pa_keys" in
      *" $pa_key "*) die "「플러그인 허용」 행이 ${pa_key} 에 둘 이상입니다 — 키마다 많아야 하나입니다" ;;
    esac
    pa_keys="$pa_keys$pa_key "
  done <<EOF
$pa_rows
EOF

  # 20a — `계정 이전 허용` rows: an account a person accepted at kickoff as a
  # place a shift may move to while the seat lane is at its usage limit. One
  # row per account, the inventory id grammar and a non-empty one-line
  # reason. Whether the account is still an unattended account in the
  # inventory is NOT checked here: the gate re-reads the run's inventory
  # snapshot at launch and records an account that no longer qualifies, so an
  # inventory change cannot block every gate call of the run.
  local fa_rows fa_row fa_key fa_keys=" "
  manifest_rows_into fa_rows FA manifest_failover_allow_rows
  while IFS= read -r fa_row; do
    [ -n "$fa_row" ] || continue
    grep -qE '^- `계정 이전 허용` \| 계정=[a-z0-9-]+ \| 사유=[^|]*[^ |]$' <<<"$fa_row" \
      || die "「계정 이전 허용」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`계정 이전 허용\` | 계정=<인벤토리 id> | 사유=<한 줄>\` 입니다: $fa_row"
    fa_key=$(printf '%s' "$fa_row" | sed -n 's/^- `계정 이전 허용` | 계정=\([a-z0-9-]*\) |.*/\1/p')
    case "$fa_keys" in
      *" $fa_key "*) die "「계정 이전 허용」 행이 계정 ${fa_key} 에 둘 이상입니다 — 계정마다 많아야 하나입니다" ;;
    esac
    fa_keys="$fa_keys$fa_key "
  done <<EOF
$fa_rows
EOF

  # 20c — the `급한 런` row: the kickoff's mark that the run is urgent. At most
  # one row, `출처` one of the three kickoff-side sources (a person's mid-run mark
  # is the run directory's marker file, never a manifest row) and a non-empty
  # one-line reason with no `|` (the row's field separator) and no trailing
  # space. The kickoff folds the intent's first line to that shape before it
  # freezes the row.
  local ur_rows ur_row ur_n=0
  manifest_rows_into ur_rows UR manifest_urgent_rows
  while IFS= read -r ur_row; do
    [ -n "$ur_row" ] || continue
    ur_n=$((ur_n + 1))
    [ "$ur_n" -le 1 ] || die "「급한 런」 행이 둘 이상입니다 — 매니페스트마다 많아야 하나입니다"
    grep -qE '^- `급한 런` \| 출처=(킥오프|핫픽스|이어받음) \| 사유=[^|]*[^ |]$' <<<"$ur_row" \
      || die "「급한 런」 행의 형식이 어긋났습니다 — 받는 형태는 \`- \`급한 런\` | 출처=<킥오프|핫픽스|이어받음> | 사유=<한 줄>\` 입니다: $ur_row"
  done <<EOF
$ur_rows
EOF

  # 20b — the `수리 사건` row: the event a repair run fixes, written by the
  # plugin's renderer and read by position. At most one — a run fixes one
  # event — and exactly five cells, the reading the gate's reader assumes: a
  # row of another width would be skipped there and leave the run checked as
  # a person's run while this check had passed it.
  local re_rows re_row re_n=0
  manifest_rows_into re_rows RE manifest_repair_rows
  while IFS= read -r re_row; do
    [ -n "$re_row" ] || continue
    re_n=$((re_n + 1))
    [ "$(printf '%s' "$re_row" | awk -F'|' '{ print NF }')" = "5" ] \
      || die "「수리 사건」 행의 칸이 다섯이 아닙니다 — 받는 형태는 \`- \`수리 사건\` | <slug> | <베이스 브랜치> | <사건 id> | <서명 sha256>\` 입니다: $re_row"
  done <<EOF
$re_rows
EOF
  [ "$re_n" -le 1 ] || die "「수리 사건」 행이 ${re_n}개입니다 — 많아야 하나입니다"

  # 21 — the entry judgment's structure, for a plan that carries one. The
  # checker beside the entry prompt asserts it: a reason for every `team-4`
  # judgment and none for `solo`, a confirmed tier never below the judged one,
  # and a `solo` graph with one design step and no audit or split, (d) a
  # `design_path` key, when present, inside its enum and matching the plan, and
  # (h) a `design_delivery` key, when present, inside its enum and with the
  # fields of a ticket-delivery plan. A plan frozen before `design_tier_judged`
  # and `design_delivery` existed has neither key and is not asserted at all.
  # The checker file is required once a key is there: a gate copy without it
  # cannot say whether the judgment holds, and refuses.
  # The parsed plan answers the key test when it is one object; any other block
  # is asked of `jq` as it stands.
  local ep_has=0 ep_k
  if manifest_plan_memo_load; then
    for ep_k in design_tier_judged design_delivery; do
      case "$MANIFEST_PLAN_MEMO" in
        *"${nl}E${tab}${ep_k}${tab}"*|*"${nl}X${tab}${ep_k}${nl}"*) ep_has=1 ;;
      esac
    done
  elif manifest_plan_json | jq -e 'type == "object" and (has("design_tier_judged") or has("design_delivery"))' >/dev/null 2>&1; then
    ep_has=1
  fi
  if [ "$ep_has" = 1 ]; then
    local ep_why
    ep_why=$(manifest_plan_json | jq -f "$ORCH_DIR/prompts/entry-plan.check.jq" 2>&1 >/dev/null) \
      || die "진입 판정이 검사기를 통과하지 못했습니다 — $(printf '%s' "${ep_why:-검사기를 돌리지 못했습니다}" | tr '\n' ' ')"
  fi

  # 22 — a `solo-audit` plan carries no design roster. The roster is the
  # person's approval of a discussion team, and on the solo path nothing runs
  # it: a frozen approval that nothing honours would let the person believe a
  # team designed the document.
  if [ "$(manifest_design_path)" = "solo-audit" ] \
     && [ -n "$(manifest_design_roster_rows_anywhere)" ]; then
    die "solo-audit 계획에 「설계 로스터」 행이 있습니다 — 로스터는 토론 경로(discuss-audit)에서만 승인합니다"
  fi
  [ "${WARN_COUNT:-0}" = "$pc_w0" ] || pc_quiet=0
  # Every cached stretch ran and none of them spoke: the verdict is offered to
  # the cache (`precache_store` writes it when the gate turned the cache on).
  [ "$pc_quiet" != 1 ] || PRECACHE_VERDICT_NEW=1
  fi

  local t_count
  lines_nonempty_count_into t_count "$t_aliases"
  log "매니페스트 검사 통과 — run-id=$RUN_ID anchor=$ANCHOR_KIND:$ANCHOR_KEY 대상 ${t_count}개"
}

manifest_design_scope() {
  # `base` or `single`. An absent key, an unparsable plan block and a value
  # outside the two all read `single` — the shape every run had before the field.
  local v
  manifest_design_scope_into v
  printf '%s' "$v"
}

manifest_design_scope_into() {
  # manifest_design_scope_into <out-var> — `manifest_design_scope`, assigned.
  local __mds_v
  manifest_plan_field_into __mds_v '.design_scope'
  case "$__mds_v" in
    base) printf -v "$1" '%s' 'base' ;;
    *) printf -v "$1" '%s' 'single' ;;
  esac
}

manifest_design_delivery() {
  # `tickets` or `slices`. An absent key and an unparsable plan block read
  # `slices` — the shape every run had before the field. A value outside the two
  # reads `slices` too, and `entry-plan.check.jq` refuses it in `check_manifest`
  # first.
  local v
  manifest_design_delivery_into v
  printf '%s' "$v"
}

manifest_design_delivery_into() {
  # manifest_design_delivery_into <out-var> — `manifest_design_delivery`, assigned.
  local __mdd_v
  manifest_plan_field_into __mdd_v '.design_delivery'
  case "$__mdd_v" in
    tickets) printf -v "$1" '%s' 'tickets' ;;
    *) printf -v "$1" '%s' 'slices' ;;
  esac
}

manifest_split_run() {
  # True when this run's graph ends at the split: a base run or a ticket-delivery
  # run. Each ticket is designed and implemented by a later run, so such a run
  # plans no segment. The values that split further — the audit's `--base` and
  # the design skill — stay on `manifest_design_scope`.
  local sc dv
  manifest_design_scope_into sc
  [ "$sc" = "base" ] && return 0
  manifest_design_delivery_into dv
  [ "$dv" = "tickets" ]
}

manifest_design_tier() {
  # The plan's `design_tier` as frozen. An absent key, `null` and an unparsable
  # plan block all print the empty string — the callers only ask whether it is
  # `solo`, and none of those may read as `solo`. A plan frozen before `solo`
  # existed carries `team-2`, `team-4`, `lead-solo` or `null`, and is printed
  # as it stands.
  local v
  manifest_plan_field_into v '.design_tier'
  case "$v" in
    null) printf '' ;;
    *) printf '%s' "$v" ;;
  esac
}

manifest_design_path() {
  # `solo-audit`, `discuss-audit` or `none` — who writes a team-4 single-scope
  # document. A value inside the enum is printed as frozen. An absent key, `null`
  # and an unparsable plan block read by the absence rule of the contract
  # sentence on `manifest_design_skill`: `discuss-audit` on a team-4
  # single-scope plan that designs, `none` on every other plan. The absence is
  # only ever a plan frozen before the key existed, and what that plan approved
  # is the discussion.
  local v sc tier req
  manifest_plan_field_into v '.design_path'
  case "$v" in
    solo-audit|discuss-audit|none) printf '%s' "$v"; return 0 ;;
  esac
  sc=''; tier=''; req=''
  manifest_design_scope_into sc
  [ "$sc" != "single" ] || manifest_plan_field_into tier '.design_tier'
  [ "$tier" != "team-4" ] || manifest_plan_field_into req '.design_required'
  if [ "$sc" = "single" ] \
     && [ "$tier" = "team-4" ] \
     && [ "$req" = "true" ]; then
    printf 'discuss-audit'
  else
    printf 'none'
  fi
}

manifest_design_skill() {
  # THE ONE CHOICE OF DESIGN SKILL. The contract sentence it rests on:
  #
  #   `design_tier` decides whether the graph carries the audit — `solo`: no
  #   `design-audit` step; `team-4`: exactly one, after the design.
  #   `design_path` records who writes a team-4 single-scope document —
  #   `solo-audit`: the lead alone; `discuss-audit`: the discussion team — and
  #   is `none` on every other plan. A plan with no `design_path` key was frozen
  #   before the key existed and reads `discuss-audit` where the key would name
  #   a writer (a team-4 single-scope design) and `none` elsewhere. Only
  #   `manifest_design_skill` turns scope, tier and path into the design skill.
  #
  # `design_arm`, the gate's snapshot field `design_skill` and the gate's
  # design-dispatch check all read it here, so the driver, the gate and the
  # routers that send the snapshot's value cannot pick different skills for one
  # plan. The scope comes first: a base run designs with the base skill whatever
  # its tier, and the base scope only takes `team-4`. A `solo` tier and a
  # `team-4` plan on the `solo-audit` path take the solo skill. Everything else —
  # a `team-4` plan on `discuss-audit` or with no key, and the `team-2` and
  # `null` of a plan frozen before `solo` existed — keeps the discussion skill.
  if [ "$(manifest_design_scope)" = "base" ]; then
    printf 'design-base-unattended'
  elif [ "$(manifest_design_tier)" = "solo" ]; then
    printf 'design-solo-unattended'
  elif [ "$(manifest_design_tier)" = "team-4" ] && [ "$(manifest_design_path)" = "solo-audit" ]; then
    printf 'design-solo-unattended'
  else
    printf 'design-discuss-unattended'
  fi
}

# The value of a declaration's `끌 수 있는가`, wherever the declaration put it:
# on the key line, or as the first non-empty line of an indented block under it.
# Prints the empty string when the key is absent or answers nothing.
#
# ONE READER FOR THE FIELD. The condition above and the assertion that every
# declaration answers parseably both go through here, so a declaration that
# reformats its answer breaks loudly in the suite rather than silently flipping
# one rule into the un-switchable set.
rule_switchable_value() {
  awk '
    /^끌 수 있는가:/ {
      sub(/^끌 수 있는가:[[:space:]]*/, "")
      if ($0 ~ /[^[:space:]]/) { print; exit }
      inblock = 1
      next
    }
    inblock {
      # An unindented line ends the block: that is the next key, not this value.
      if ($0 ~ /^[^[:space:]]/) exit
      sub(/^[[:space:]]+/, "")
      if ($0 ~ /[^[:space:]]/) { print; exit }
    }
  ' "$1"
}

# RULE NAMES ARE COMPARED IN ONE NORMAL FORM. A rule's name is its file name, and
# a Korean file name created on macOS is stored decomposed (NFD) while every
# literal in this code, every manifest key typed by a person and every tree
# object holds it composed (NFC). Compared as bytes, a decomposed catalog
# matched none of the names the gate special-cases — measured: a pre-authorized
# review post fell into an approval wait because `사전-인가-대조` was not
# recognised and read the wrong argv. So every rule name, from a file or from a
# manifest key, goes through `rule_name_canon` before it is compared, and the
# file's own bytes are kept only to open the file.

# rule_name_canon — read lines on stdin and print each in NFC, in one process.
# A line that is not valid UTF-8 passes through as it came. Without perl or its
# normalisation module the input passes through unchanged and the status is 1,
# so a caller can say that names are being compared as bytes.
rule_name_canon() {
  if ! command -v perl >/dev/null 2>&1; then
    cat
    return 1
  fi
  perl -e '
    my $ok = eval { require Unicode::Normalize; require Encode; 1 };
    while (my $l = <STDIN>) {
      chomp $l;
      if ($ok) {
        my $s = eval { Encode::decode("UTF-8", $l, Encode::FB_CROAK() | Encode::LEAVE_SRC()) };
        $l = Encode::encode("UTF-8", Unicode::Normalize::NFC($s)) if defined $s;
      }
      print "$l\n";
    }
    exit($ok ? 0 : 1);
  '
}

# rule_catalog <rules-dir> — one line per declaration, `<declaration path><TAB>
# <canonical name>`, ascending by the declaration's `순서:` field. A declaration
# with no `순서:` sorts last (999) rather than being dropped — a rule missing one
# field is still a rule. The path keeps the disk's bytes, so it and the checker
# beside it (`${path%.rule}.sh`) open whatever form the file system holds; only
# the name is normalised, once for the whole catalog. The status is
# `rule_name_canon`'s.
rule_catalog() {
  local d="$1" f n decls names canon rc=0 nl='
' tab='	' b c ord='' one=1
  local -a files=()
  for f in "$d"/*.rule; do
    [ -f "$f" ] || continue
    files+=("$f")
    case "$f" in /*) ;; *) one=0 ;; esac
    case "$f" in *=*|*"$nl"*|*"$tab"*) one=0 ;; esac
    [ -r "$f" ] || one=0
  done
  [ "${#files[@]}" -gt 0 ] || return 0
  # One `awk` reads the `순서:` of every declaration when each path is absolute,
  # readable and free of `=`, tab and newline (an `awk` operand with `=` is an
  # assignment): the digits after the first `순서:` line's colon and spaces, or
  # 999 when that line has none or there is no such line. Any other path takes
  # one `sed` per declaration, which reads the same value.
  if [ "$one" = 1 ]; then
    ord=$(LC_ALL=C awk '
      !(FILENAME in got) && /^순서:/ {
        got[FILENAME] = 1
        s = $0; sub(/^순서: */, "", s)
        v[FILENAME] = match(s, /^[0-9]+/) ? substr(s, 1, RLENGTH) : ""
      }
      END {
        for (i = 1; i < ARGC; i++) {
          f = ARGV[i]
          printf "%s\t%s\n", ((f in v) && v[f] != "") ? v[f] : 999, f
        }
      }' "${files[@]}" 2>/dev/null) || one=0
  fi
  if [ "$one" != 1 ]; then
    ord=''
    for f in "${files[@]}"; do
      # Quit AFTER a match, not on the first line: `/./q` tests the pattern
      # space, which is never empty, so it ends the script before the
      # address that matters is ever reached.
      n=$(sed -n '/^순서:/{s/^순서: *\([0-9][0-9]*\).*/\1/p;q;}' "$f")
      [ -n "$n" ] || n=999
      ord="$ord$n$tab$f$nl"
    done
    ord="${ord%"$nl"}"
  fi
  b=$(sort -n <<< "$ord")
  decls=''
  while [ -n "$b" ]; do
    f=${b%%"$nl"*}
    case "$b" in *"$nl"*) b=${b#*"$nl"} ;; *) b="" ;; esac
    f=${f#*"$tab"}; f=${f%%"$tab"*}
    decls="$decls$f$nl"
  done
  decls="${decls%"$nl"}"
  [ -n "$decls" ] || return 0
  names=""
  b="$decls"
  while [ -n "$b" ]; do
    f=${b%%"$nl"*}
    case "$b" in *"$nl"*) b=${b#*"$nl"} ;; *) b="" ;; esac
    f=${f##*/}
    names="$names${f%.rule}$nl"
  done
  canon=$(rule_name_canon <<< "${names%"$nl"}") || rc=$?
  b="$decls"; c="$canon"
  while [ -n "$b" ]; do
    f=${b%%"$nl"*}
    case "$b" in *"$nl"*) b=${b#*"$nl"} ;; *) b="" ;; esac
    n=${c%%"$nl"*}
    case "$c" in *"$nl"*) c=${c#*"$nl"} ;; *) c="" ;; esac
    printf '%s%s%s\n' "$f" "$tab" "$n"
  done
  return "$rc"
}

# The `## 룰 설정` section with every key normalised: one `<canonical key><TAB>
# <value>` line per key, the first occurrence of a canonical key winning, as the
# section reader's first match does. Filled once per manifest snapshot and kept
# in this process, so the caller that fills it must not be inside a command
# substitution — `rule_setting_load` is that caller. A manifest with no such
# section, or a section with no key lines, starts no normalisation process.
#
# ONLY THE KEY COLUMN IS NORMALISED; the value keeps the manifest's bytes. The
# binding digest freezes a rule line only when its value is the composed `켬` or
# `끔` byte for byte (the `R` record of the manifest memo and
# `manifest_rule_lines`), so a decomposed `끔` normalised here would switch a
# rule off through a line the digest never froze, and a later edit of that line
# would pass the digest comparison unseen. A value in any other form therefore
# reads as itself and switches nothing.
RULE_SETTING_FOR=""; RULE_SETTING_TAB=""; RULE_SETTING_CANON_RC=0
rule_setting_load() {
  local for raw keys canon b c line k out nl='
' tab='	'
  if manifest_memo_on; then for="memo:${MANIFEST_MEMO_GEN:-0}:$MANIFEST"; else for=""; fi
  if [ -n "$for" ] && [ "$for" = "$RULE_SETTING_FOR" ]; then return 0; fi
  if manifest_memo_on; then
    manifest_memo_all_into raw "F	룰 설정	"
  else
    raw=$(awk '
      $0 == "## 룰 설정" { inb=1; next }
      inb && /^## / { exit }
      inb {
        p = index($0, "**: ")
        if (substr($0, 1, 2) == "**" && p > 3) print substr($0, 3, p - 3) "\t" substr($0, p + 4)
      }
    ' "$MANIFEST" </dev/null 2>/dev/null)
  fi
  RULE_SETTING_CANON_RC=0
  if [ -z "$raw" ]; then
    RULE_SETTING_TAB=""
  else
    keys=""; b="$raw"
    while [ -n "$b" ]; do
      line=${b%%"$nl"*}
      case "$b" in *"$nl"*) b=${b#*"$nl"} ;; *) b="" ;; esac
      keys="$keys${line%%"$tab"*}$nl"
    done
    canon=$(printf '%s' "$keys" | rule_name_canon) || RULE_SETTING_CANON_RC=$?
    # Pair each normalised key with its own line's value bytes. A key the
    # normaliser printed no line for keeps its raw bytes.
    out=""; b="$raw"; c="$canon"
    while [ -n "$b" ]; do
      line=${b%%"$nl"*}
      case "$b" in *"$nl"*) b=${b#*"$nl"} ;; *) b="" ;; esac
      if [ -n "$c" ]; then
        k=${c%%"$nl"*}
        case "$c" in *"$nl"*) c=${c#*"$nl"} ;; *) c="" ;; esac
      else
        k=${line%%"$tab"*}
      fi
      case "$line" in
        *"$tab"*) out="$out$k$tab${line#*"$tab"}$nl" ;;
        *) out="$out$k$nl" ;;
      esac
    done
    RULE_SETTING_TAB=${out%"$nl"}
  fi
  RULE_SETTING_FOR="$for"
  return 0
}

# rule_setting_value <canonical name> — the value of that rule's key in
# `## 룰 설정`, whichever normal form the key was typed in; empty when absent.
rule_setting_value() {
  rule_setting_load
  local nl='
' rest
  case "$nl$RULE_SETTING_TAB" in
    *"$nl$1	"*)
      rest="$nl$RULE_SETTING_TAB"
      rest="${rest#*"$nl$1	"}"
      printf '%s' "${rest%%"$nl"*}"
      ;;
  esac
}

# The BASE BRANCH, which the binding digest freezes and nothing verified. Every
# other target field is compared against the disk before it is frozen; this one
# was consumed straight out of the manifest by `base_branch` and returned
# verbatim to every caller — merge target, review range, the binding tuple of an
# approval. A typo, a deleted branch, or another repository's branch name was
# therefore promoted to an invariant that a later run could never satisfy and
# that no check ever contradicted.
#
# The shape that produces a wrong value is ordinary rather than exotic: kickoff
# runs in whichever linked worktree happened to be current, and `base_branch`'s
# fallback — origin/HEAD first, the checked-out HEAD only after — never runs at
# all once the manifest carries a value. So one worktree's incidental checkout
# becomes the run's base branch.
#
# THIS IS NOT PART OF `check_manifest`, and that separation is the point. The
# gate sources this file and calls `check_manifest` on every act, so a check
# living there runs on every gate call of every stage — and a base branch that
# stops resolving MID-RUN (a deleted local branch, a re-cloned target) would then
# hard-stop every remaining act with no way back: the value is frozen into the
# binding digest, so repairing the manifest moves the digest and the next call is
# refused for a second reason. Kickoff is the one moment where a refusal is both
# actionable and cheap, so the check is made once, there.
#
# THE ACCEPTED SET IS THE CONSUMED SET, AND THE CONSUMER FETCHES FIRST. `base_sha`
# resolves `refs/remotes/origin/…` and nothing else, so a name that exists only as
# a local head passed kickoff and died later at worktree creation — accepting more
# than the consumer can use is the same defect as freezing an unverified value, one
# step further downstream. But the consumption site calls `base_fetch` on the line
# above `base_sha`, so the consumed set is the remote-tracking set AFTER a fetch
# while kickoff was reading it before one. That made the accepted set a proper
# subset, and every shape whose base branch exists on the server but is not yet in
# this clone — a single-branch clone, a branch created after the clone, a narrowed
# `remote.origin.fetch` — went from completing normally to a hard stop at kickoff.
# Fetching here is what makes the two sets the same set rather than widening the
# check back out. A target with no `origin` has no remote-tracking set: `base_ref`
# hands its consumers `refs/heads/…`, so for that target the consumed set is the
# local head set and the check reads the same set.
check_base_branches() {
  local a wt bb
  for a in $(target_aliases); do
    bb=$(target_field "$a" '베이스 브랜치')
    base_fetch "$a"
    # `(없음)` is the declaration that this target names no base branch, and it
    # is `base_branch` that turns that into a derived one. THE DERIVED VALUE IS
    # VERIFIED TOO: it is frozen into `$RUN_DIR/base-branch.<alias>` and then
    # carried into the worktree branch point, the ledger's base sha, the external
    # drift comparison and the rebase target, so exempting this arm left the one
    # branch that most needs checking as a silent host-dependent guess — the
    # derivation falls back to whatever HEAD a person happens to have checked out
    # in the main worktree. `base_branch` owns the check; a subshell keeps its
    # `BASE_BRANCH` assignment from leaking into a run that has not started yet.
    case "$bb" in
      ''|'(없음)')
        if target_has_origin "$a"; then
          ( base_branch "$a" >/dev/null ) \
            || die "대상 '$a' 은 베이스 브랜치를 선언하지 않았고 유도값도 그 레포의 원격 추적 ref 로 해소되지 않습니다 ($(base_fetch_note); refs/remotes/origin/<유도값> 없음 — base_sha 가 소비할 수 있는 형태여야 합니다)"
        else
          ( base_branch "$a" >/dev/null ) \
            || die "대상 '$a' 은 베이스 브랜치를 선언하지 않았고 유도값도 그 레포의 로컬 브랜치 ref 로 해소되지 않습니다 ($(base_fetch_note); refs/heads/<유도값> 없음 — base_sha 가 소비할 수 있는 형태여야 합니다)"
        fi
        continue ;;
    esac
    wt=$(target_field "$a" '메인 워크트리')
    # Verified in the MAIN worktree because refs are shared across every linked
    # worktree of one repository.
    if target_has_origin "$a"; then
      ( cd "$wt" && git rev-parse --verify --quiet "refs/remotes/origin/$bb" >/dev/null 2>&1 ) \
        || die "대상 '$a' 의 베이스 브랜치가 그 레포의 원격 추적 ref 로 해소되지 않습니다: $bb ($(base_fetch_note); refs/remotes/origin/$bb 없음 — base_sha 가 소비할 수 있는 형태여야 합니다)"
    else
      ( cd "$wt" && git rev-parse --verify --quiet "refs/heads/$bb" >/dev/null 2>&1 ) \
        || die "대상 '$a' 의 베이스 브랜치가 그 레포의 로컬 브랜치 ref 로 해소되지 않습니다: $bb ($(base_fetch_note); refs/heads/$bb 없음 — base_sha 가 소비할 수 있는 형태여야 합니다)"
    fi
  done
}

# A target with no `origin` can go no further than the `커밋` cutpoint: every
# rung above it — `브랜치` included — either pushes, opens a pull request or
# merges on a server, or was never measured to stay off one, so a higher
# cutpoint on such a target parks the segment at its first remote act in the
# night. Refused here, where the person who froze the manifest can still start
# a new kickoff with a lower cutpoint.
#
# KICKOFF ONLY, for the reason `check_base_branches` is: the gate re-enters
# `check_manifest` on every act, and a remote added or removed mid-run would
# turn a check living there into a hard stop of every remaining act. It runs on
# both start paths — the seat's `--preflight` before the immediate start, and
# `run.sh --manifest` itself on the deferred one. A target with `origin` is not
# touched. An unreadable cutpoint token was already refused by `check_manifest`;
# the stop below only keeps this function from comparing an empty index.
check_local_only_cutpoints() {
  local a ct ci commit_i
  commit_i=$(cutpoint_index '커밋') || die "절단점 어휘에 커밋이 없습니다"
  for a in $(target_aliases); do
    target_has_origin "$a" && continue
    ct=$(target_field "$a" '절단점')
    ci=$(cutpoint_index "$ct") || die "대상 '$a' 의 절단점 토큰이 어휘에 없습니다"
    [ "$ci" -le "$commit_i" ] \
      || die "대상 '$a' 은 원격이 없어 절단점 커밋까지만 갈 수 있습니다: $ct"
  done
}

# Manifest-derived paths. `BASE` from the declared worktree, everything else
# from the run id — which is what closes the aliasing of two runs of one
# document onto one ledger, one report, one worktree path and one session uuid.
run_dirname_into() {
  # run_dirname_into <out-var> <path> — what `dirname <path>` prints, without
  # its newline, read with parameter expansion: trailing slashes are dropped,
  # then the last component and the slashes before it; a path with no slash
  # left gives `.`, and one that runs out of characters gives `/`.
  local __rdn_p="$2"
  if [ -z "$__rdn_p" ]; then printf -v "$1" '%s' '.'; return 0; fi
  while [ "${__rdn_p%/}" != "$__rdn_p" ] && [ -n "${__rdn_p%/}" ]; do __rdn_p="${__rdn_p%/}"; done
  if [ "$__rdn_p" = "/" ]; then printf -v "$1" '%s' '/'; return 0; fi
  case "$__rdn_p" in
    */*) ;;
    *) printf -v "$1" '%s' '.'; return 0 ;;
  esac
  __rdn_p="${__rdn_p%/*}"
  while [ "${__rdn_p%/}" != "$__rdn_p" ] && [ -n "${__rdn_p%/}" ]; do __rdn_p="${__rdn_p%/}"; done
  [ -n "$__rdn_p" ] || __rdn_p=/
  printf -v "$1" '%s' "$__rdn_p"
}

derive_paths_from_manifest() {
  local _dp_cg _dp_d
  manifest_hdr_field_into BASE 'origin-worktree'
  [ -n "$BASE" ] || BASE=$(git rev-parse --show-toplevel)
  dir_common_git_into _dp_cg "$BASE"
  run_dirname_into BASE "$_dp_cg"
  GRANT="$BASE/docs/pipeline-grant/$RUN_ID.md"
  LEDGER="$BASE/docs/pipeline-run/$RUN_ID.md"
  manifest_field_into DOC '요소' '설계 문서'
  # The document key has TWO branches and only one of them is repo-relative.
  # The shared contract defines it as the path relative to the document's own
  # repository root when one contains it, and otherwise as the ABSOLUTE path
  # with the leading separator removed — which is the normal shape in a polyrepo
  # workspace, where the repositories are siblings and the documents describing
  # work across them belong to none of them. Composing `$BASE/$key` on both
  # branches produced a path like `<repo>/Users/…/docs/x.md`, which exists
  # nowhere, and the digest was then taken of a file that was not there.
  #
  # Existence is the discriminator because the key itself carries no marker: the
  # two branches are textually indistinguishable. The repo-relative reading is
  # tried first since it is the primary branch, and the composed form is kept on
  # total failure so the error names a path rather than an empty string.
  #
  # BUT EXISTENCE IS UNDEFINED ON A RUN WHOSE DOCUMENT IS YET TO BE WRITTEN.
  # `design_required=true` is exactly that run: neither candidate is a file at
  # derivation time, so both checks fail and the fallback silently picks the
  # repo-relative reading. In a polyrepo workspace that is the wrong branch, and
  # the design stage then writes its document to `<repo>/Users/…/docs/x.md` —
  # measured, on a run whose design stage produced a document nothing could
  # find. The containing DIRECTORY is the discriminator on that path: it exists
  # before the document does, in the same order the file checks are tried, so a
  # key that resolves nowhere still ends on the fallback.
  case "$DOC" in ''|'(없음)') DOC=""; DOC_KEY="$ANCHOR_KEY"; DOC_DIR="$BASE" ;;
    *) DOC_KEY=$DOC
       run_dirname_into _dp_d "$DOC"
       if [ -f "$BASE/$DOC" ]; then DOC="$BASE/$DOC"
       elif [ -f "/$DOC" ];   then DOC="/$DOC"
       elif [ -d "$BASE/$_dp_d" ]; then DOC="$BASE/$DOC"
       elif [ -d "/$_dp_d" ];       then DOC="/$DOC"
       else DOC="$BASE/$DOC"
       fi
       run_dirname_into DOC_DIR "$DOC" ;;
  esac
  # The document's OWN base, by the same rule the shared contract uses to place
  # a sidecar: its repository's main worktree root when a root contains it, and
  # its own directory otherwise. The audit sidecar resolves against this and not
  # against the run's `BASE` — for an out-of-repo document those are different
  # directories, and the predicate was reporting artifacts absent while they sat
  # beside the document.
  DOC_BASE="$BASE"
  if [ -n "$DOC" ]; then
    local _droot=""
    _droot=$( { cd "$DOC_DIR" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null; } || true)
    DOC_BASE="$DOC_DIR"
    if [ -n "$_droot" ]; then
      case "$DOC" in
        "$_droot"/*)
          _dp_cg=$(cd "$_droot" && git rev-parse --path-format=absolute --git-common-dir) || _dp_cg=""
          run_dirname_into DOC_BASE "$_dp_cg" ;;
      esac
    fi
  fi
  SLUG="$RUN_ID"
  # Document identity, derived by the SAME rule the document entry uses, so the
  # audit sidecar resolves to one location no matter which entry started the
  # run. Empty when the run names no document — the audit stage has nothing to
  # read then, and its predicate refuses rather than globbing a bare directory.
  case "$DOC_KEY" in
    ''|'(없음)') DOC_SLUG="" ;;
    *)           DOC_SLUG=${DOC_KEY%.md}; DOC_SLUG=${DOC_SLUG//\//-} ;;
  esac
}

# ---------------------------------------------------------------------------
# Document digests. "The design document is byte-invariant" is FALSE — two
# places legitimately change it: the audit's reconciliation pass, and the
# implementation arm's two reserved write forms. So there are two digests.
#
#   whole    — what the audit hashes into its own freeze window. Not ours.
#   binding  — the surface a segment plan was derived from, computed with the
#              verification-grade and verification-record lines filtered out.
#              Invariant to the implementation arm's writes BY CONSTRUCTION.
#
# Two properties of the filter are load-bearing. It is SECTION-SCOPED, not
# file-wide: a `검증 등급:` string elsewhere in the document is ordinary prose
# and dropping it would make the digest blind to a real edit. And it is
# TOLERANT of every legacy rendering — bullet or not, bold or not — because a
# filter strict on only the canonical form misses a legacy line at exactly the
# flip it exists to hide, and the digest then moves for the one reason it must
# not.
#
# What this digest does NOT promise: invariance from kickoff to merge. The
# audit's reconciliation edits are not filtered out, so they DO move it — and
# that is the intent, because those edits invalidate the plan.
# ---------------------------------------------------------------------------
# NORMALIZED before hashing. Unnormalized, this digest moved on whitespace alone,
# which disqualified it as a comparison predicate — a re-convergence that only
# re-wrapped a paragraph would read as a moved binding surface. The three
# normalizations below were measured against five cases: the three no-op edits
# stay invariant, a binding-tier edit still moves it (with a non-empty diff, so
# the invariance is not vacuous), and a moved section still moves it.
binding_digest() {
  # A RUN MAY HAVE NO DOCUMENT AT ALL. The manifest grammar makes the design
  # document one optional element of a run, and four of the five anchor kinds
  # normally carry none — so "no document" is a first-class state here, not an
  # error. Without this guard `awk` gets no file operand, reads STDIN instead,
  # and the driver blocks forever on a terminal that is not there.
  [ -n "$DOC" ] || { printf '(없음)'; return 0; }
  awk '
    /^## / { insec = ($0 ~ /^## 구현 시 검증 항목[[:space:]]*$/) ? 1 : 0 }
    insec && /^(- )?(\*\*검증 등급\*\*|검증 등급): / { next }
    insec && /^(- )?(\*\*구현 시 검증 기록\*\*|구현 시 검증 기록): / { next }
    { print }
  ' "$DOC" \
    | tr -d '\r' \
    | sed 's/[[:space:]]*$//' \
    | awk '{ if ($0 == "") { blank = 1; next } if (blank && seen) print ""; blank = 0; seen = 1; print }' \
    | shasum -a 256 | cut -d' ' -f1
}

# Same reason as above, different symptom: `shasum -a 256 ""` prints
# "shasum: : No such file or directory" and yields an empty field, so a
# documentless run died on the FIRST ledger row it tried to write.
whole_digest() {
  [ -n "$DOC" ] || { printf '(없음)'; return 0; }
  shasum -a 256 "$DOC" | cut -d' ' -f1
}

# ---------------------------------------------------------------------------
# The run's specification when there is no design document.
#
# A documentless run is not an underspecified one — its specification is the
# manifest, which names the anchor, the targets, their cutpoints and the
# authorization. What it lacked was a FILE, and every downstream consumer takes
# a path: the planner's judgment call reads its input from one, and a stage
# prompt interpolates one as its first token. Passing the empty string produced
# a prompt whose first `.md` token was the following quoted argument.
#
# So the brief is a real file with a real path, written once per run and reused.
# It states the absence outright rather than imitating a design document,
# because a planner handed something shaped like a design would infer sections
# that were never written.
write_anchor_brief() {
  local f="$1"
  { printf '# 앵커 브리프 — 설계 문서 없는 런\n\n'
    printf '이 런에는 설계 문서가 없다. 런의 명세는 아래 매니페스트가 전부이며,\n'
    printf '설계 문서를 전제하는 절은 이 런에 존재하지 않는다.\n\n'
    printf -- '- 런 id: %s\n' "$RUN_ID"
    printf -- '- 앵커 종류: %s\n' "$ANCHOR_KIND"
    printf -- '- 앵커 키: %s\n\n' "$ANCHOR_KEY"
    printf '## 매니페스트\n\n'
    if [ -n "$MANIFEST" ] && [ -f "$MANIFEST" ]; then cat "$MANIFEST"; else printf '(매니페스트를 읽을 수 없다)\n'; fi
  } > "$f"
}

# The path every document consumer takes: the document when the run has one, the
# brief when it does not. One accessor rather than a guard at each call site —
# the call sites are not exhaustible, and a new one written without the guard
# reintroduces the empty argument silently.
doc_arg() {
  local f
  [ -n "$DOC" ] && { printf '%s' "$DOC"; return 0; }
  f="$RUN_DIR/anchor-brief.md"
  [ -f "$f" ] || write_anchor_brief "$f"
  printf '%s' "$f"
}

# ---------------------------------------------------------------------------
# Workflow declaration — `## 구현 슬라이싱`
#
# The heading is not new: it is already a trigger of the planner's author-
# grouping rule and it already exists in the corpus. What was missing was
# FIELDS, and the measured consequence of that absence was stark — two
# documents differing by exactly one heading line produced 1 segment and 10.
#
# The declaration is parsed by the SHELL, not judged by the model. The planner
# was observed recognising an author grouping and then overriding it on safety
# grounds, so a field-complete declaration bypasses the planning dispatch
# entirely; only the paths that still rely on judgement carry a gate.
#
# ONE SCANNER, TWO CONSUMERS. Existence and body extraction must come from the
# same pass. Deciding existence with a bare grep and extracting the body with a
# fence-aware pass puts a document that merely EXPLAINS the grammar into
# "exists: true, body: empty" — which routes to the ungoverned branch and parks
# a document that never declared a slicing at all. The files that will carry
# this explanation include this driver's own contract docs, so it is not
# hypothetical.
# ---------------------------------------------------------------------------

# Emit the document with every fenced span blanked out, preserving line numbers.
#
# Three rules, and each of them is load-bearing:
#   1. lines inside a fence are invisible to the parse — HEADINGS AND FIELD
#      LINES ALIKE. Skipping only headings leaves "exists but empty".
#   2. a fence closes per CommonMark: same character, at least as long, and no
#      info string. So ``` does not close a ```` span, and ```text does not
#      close a ``` span. A parser that toggles on every fence marker falls out
#      of the span at a nested one — and the line that lands in that window is
#      the user's verbatim free text, the least trustworthy content in the
#      system and the only place an unauthorised heading could appear.
#   3. an UNCLOSED fence is a hard error, never a silent demotion. Everything
#      after it would read as "inside", so a declaration would quietly become
#      an ungoverned document — the exact failure this grammar exists to close.
defenced() {
  awk '
    function fence_char(l,   c) { c = substr(l, 1, 1); return (c == "`" || c == "~") ? c : "" }
    function fence_len(l, c,   n) { n = 0; while (substr(l, n + 1, 1) == c) n++; return n }
    {
      line = $0
      probe = line; sub(/^[ \t]+/, "", probe)
      ch = fence_char(probe)
      if (ch != "") {
        n = fence_len(probe, ch)
        if (n >= 3) {
          info = substr(probe, n + 1); gsub(/[ \t]/, "", info)
          if (!inf) { inf = 1; fch = ch; flen = n; print ""; next }
          else if (ch == fch && n >= flen && info == "") { inf = 0; print ""; next }
        }
      }
      if (inf) { print "" } else { print line }
    }
  ' "$1"
}

# Unclosed-fence detection is its OWN pass, not a status smuggled out of the
# scanner. A pipeline's exit status is the rightmost command's, so an `awk`
# that exited 3 behind a `grep` reports grep's status and the hard error is
# silently downgraded to "no declaration" — which is precisely the quiet
# demotion this rule exists to prevent. Measured: it downgraded on the first
# try.
fence_unclosed() {
  awk '
    function fence_char(l,   c) { c = substr(l, 1, 1); return (c == "`" || c == "~") ? c : "" }
    function fence_len(l, c,   n) { n = 0; while (substr(l, n + 1, 1) == c) n++; return n }
    {
      probe = $0; sub(/^[ \t]+/, "", probe)
      ch = fence_char(probe)
      if (ch == "") next
      n = fence_len(probe, ch); if (n < 3) next
      info = substr(probe, n + 1); gsub(/[ \t]/, "", info)
      if (!inf) { inf = 1; fch = ch; flen = n }
      else if (ch == fch && n >= flen && info == "") { inf = 0 }
    }
    END { exit (inf ? 0 : 1) }
  ' "$1"
}

# Existence, via the same scanner.
slicing_present() {
  local doc="$1" n
  fence_unclosed "$doc" && return 3
  n=$(defenced "$doc" | grep -cE '^## 구현 슬라이싱$' || true)
  [ "$n" -le 1 ] || return 2   # ambiguous: two declarations, hard error
  [ "$n" = "1" ]
}

# Body of the declaration, via the same scanner.
#
# This reader and `slice_field` read their input to the end and stop printing
# instead of calling `exit`, for the reason the readers of `## 구현 시 검증 항목`
# below give:
# under the gate's `set -o pipefail`, a reader that leaves early kills its
# writer with SIGPIPE once the rest of the document outgrows the pipe buffer,
# and the reader's match comes back as status 141.
slicing_body() {
  defenced "$1" | awk 'done { next } /^## 구현 슬라이싱$/{inb=1; next} inb && /^## /{done=1; next} inb {print}'
}

slice_ids() { slicing_body "$1" | sed -n 's/^### 슬라이스 \([A-Za-z0-9][A-Za-z0-9]*\).*/\1/p'; }

slice_field() {
  # slice_field <doc> <id> <key>
  # The id must end where the heading's id ends: a bare prefix match lets
  # `### 슬라이스 B` open the block of an earlier `### 슬라이스 B0 — …`.
  # The character after the id is tested with index(), not a regex: macOS awk
  # counts substr() in bytes but matches regexes on wide characters, so a lone
  # UTF-8 lead byte cut off before `—`, `·` or a Hangul syllable aborts it.
  # An empty next character (the line ends with the id) is tested on its own,
  # since awks disagree on what index() returns for an empty needle.
  slicing_body "$1" | awk -v id="### 슬라이스 $2" -v key="$3" '
    BEGIN { idch = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789" }
    done { next }
    index($0, id) == 1 {
      c = substr($0, length(id) + 1, 1)
      if (c == "" || index(idch, c) == 0) { inb = 1; next }
    }
    inb && /^### /     { done = 1; next }
    inb { pat = "^\\*\\*" key "\\*\\*: "; if ($0 ~ pat) { sub(pat, "", $0); print; done = 1; next } }
  '
}

# The optional `**잔여 항목**` field, one verbatim `### R<n>` heading per line.
# The field writes each heading in 「」 and joins them with a comma, so `」,「`
# with any spacing around an ASCII or fullwidth comma is the separator; a
# heading that itself contains one is not expressible. An absent field and the
# value `없음` — the spelling `**선행**` uses for an empty list — both print
# nothing: the slice owns no item.
slice_residual_headings() {
  # slice_residual_headings <doc> <id>
  slice_field "$1" "$2" '잔여 항목' | awk '$0 == "없음" { next } {
    n = split($0, part, /」[ \t]*(,|，)[ \t]*「/)
    for (i = 1; i <= n; i++) {
      s = part[i]; sub(/^[ \t]*「/, "", s); sub(/」[ \t]*$/, "", s)
      if (s != "") print s
    }
  }'
}

implement_slice_count() {
  # implement_slice_count <doc> — blocks of `## 구현 슬라이싱` whose `**스킬**` is
  # implement. Zero for a document with no declaration.
  local id n=0
  for id in $(slice_ids "$1"); do
    [ "$(slice_field "$1" "$id" '스킬')" = "implement" ] && n=$((n + 1))
  done
  printf '%s' "$n"
}

# ---------------------------------------------------------------------------
# Readers of one `### R<n>.` item of `## 구현 시 검증 항목`, shared with the
# gate's check of a seat answer to a `/ ladder-unsettled` halt record. Every
# key is read in the tolerant spelling `^(- )?(\*\*<key>\*\*|<key>): <value>$`.
#
# Every reader here reads its input to the end and stops printing instead of
# calling `exit`: the gate runs under `set -o pipefail`, and a reader that left
# early would kill `defenced` with SIGPIPE on a document whose remainder is
# larger than the pipe buffer, turning a match into status 141.
#
# residual_item_lines <doc> <R<n>> — the item's body, heading excluded.
residual_item_lines() {
  defenced "$1" | RIL_LABEL="$2" awk '
    done { next }
    /^## / { if (inr) { done = 1; next } }
    $0 == "## 구현 시 검증 항목" { inr = 1; next }
    !inr { next }
    /^### / {
      if (inb) { done = 1; next }
      if (match($0, /^### R[0-9]+/) && substr($0, 5, RLENGTH - 4) == ENVIRON["RIL_LABEL"]) inb = 1
      next
    }
    inb { print }
  '
}

# residual_item_value <doc> <R<n>> <key> — the first value of <key>, trailing
# blanks trimmed; nothing when the item or the key is absent.
residual_item_value() {
  residual_item_lines "$1" "$2" | RIV_KEY="$3" awk '
    found { next }
    {
      k = ENVIRON["RIV_KEY"]; s = $0
      sub(/^- /, "", s)
      if (index(s, "**" k "**: ") == 1) s = substr(s, length(k) + 7)
      else if (index(s, k ": ") == 1) s = substr(s, length(k) + 3)
      else next
      sub(/[ \t\r]+$/, "", s); print s; found = 1
    }
  '
}

# residual_items_pending <doc> — the label (R<n>) of every item whose grade
# still reads `구현 시 검증`, one per line, in document order.
residual_items_pending() {
  defenced "$1" | awk '
    done { next }
    /^## / { if (inr) { done = 1; next } }
    $0 == "## 구현 시 검증 항목" { inr = 1; next }
    !inr { next }
    /^### / { label = ""; if (match($0, /^### R[0-9]+/)) label = substr($0, 5, RLENGTH - 4); next }
    label != "" && /^(- )?(\*\*검증 등급\*\*|검증 등급): 구현 시 검증$/ { print label }
  '
}

# residual_item_block_class <doc> <R<n>> — the item's block class. A
# `차단 부류` of `코드-부재` pairs only with `잔여 사유: 구현 필요`, and
# `사람-환경`/`외부-준비` only with `잔여 사유: 검증 차단`; a `구현 필요` item
# without the field reads `코드-부재`. Anything else — no field on another
# reason, a value outside the three, a mismatched pair — reads `미분류`.
residual_item_block_class() {
  local cls reason
  cls=$(residual_item_value "$1" "$2" '차단 부류')
  reason=$(residual_item_value "$1" "$2" '잔여 사유')
  case "$cls" in
    '') [ "$reason" = "구현 필요" ] && { printf '코드-부재'; return 0; } ;;
    코드-부재) [ "$reason" = "구현 필요" ] && { printf '%s' "$cls"; return 0; } ;;
    사람-환경|외부-준비) [ "$reason" = "검증 차단" ] && { printf '%s' "$cls"; return 0; } ;;
  esac
  printf '미분류'
}

# residual_item_w3_marked <doc> <R<n>> — 0 when the item's `필요한 것` line is
# the W3 form `**필요한 것**: 저장소 <경로> · 프로필 <이름> — 존재 확인 <date>`.
residual_item_w3_marked() {
  local body
  body=$(residual_item_lines "$1" "$2") || return 1
  grep -qE '^(- )?(\*\*필요한 것\*\*|필요한 것): 저장소 [^ ]+ · 프로필 [^ ]+ — 존재 확인 [0-9]{4}-[0-9]{2}-[0-9]{2}$' <<<"$body"
}

# residual_item_after_explicit <doc> <R<n>> — 0 when the item states
# `검증 시점: 구현 후` on a line of its own: the same anchored line
# residual_share_missing excuses.
residual_item_after_explicit() {
  local body
  body=$(residual_item_lines "$1" "$2") || return 1
  grep -qE '^(- )?(\*\*검증 시점\*\*|검증 시점): 구현 후[ \t]*$' <<<"$body"
}

# residual_items_malformed <doc> — the machine-checkable part of the
# verification contract's well-formedness predicate over `## 구현 시 검증 항목`,
# for an unattended design skill to run on its own saved document before it
# freezes it or writes a halt record. One line per violation,
# `<label><TAB><field><TAB><reason>`; a violation of the whole document is
# labelled `문서`. Exit 0 when there is none (and when the section is absent),
# 1 when there is one, 2 when the document cannot be read or has an unclosed
# fence.
#
# What it checks, per item: the eight required fields; the closed values of
# 분류, 잔여 사유, 검증 등급, 차단 부류, 검증 시점, 실행 주의 and 반증 시 처리
# (an optional field only when its line is present); a present `차단 부류`
# line that residual_item_block_class does not read back as its own value; a
# terminal grade whose next line is not a `구현 시 검증 기록` line; a `/tmp`
# literal anywhere in the item, fenced recipe lines included; a `실패 시 영향`
# value beginning with `§` that no heading of the document resolves; a
# sub-heading of the section that is not `### R<n>.` and a label used twice.
# Across the document outside fences: the save-forbidden grade `미검증` in its
# line form and its inline-tag form.
#
# What it leaves alone: the line rendering (a leading bullet, a key without
# bold) — the readers above take all four renderings — and whether a
# `사람-환경`/`외부-준비` item states `검증 시점: 구현 후`, which the design
# ladder's own rule decides.
residual_items_malformed() {
  local doc="$1" out cls_lines label cls n
  [ -n "$doc" ] && [ -f "$doc" ] && [ -r "$doc" ] || { echo "residual_items_malformed: 문서를 읽을 수 없음 — $doc" >&2; return 2; }
  if fence_unclosed "$doc"; then
    echo "residual_items_malformed: 닫히지 않은 펜스 — $doc" >&2
    return 2
  fi
  out=$(defenced "$doc" | awk '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function clean(s) { gsub(/\t/, " ", s); return s }
    function emit(l, f, r) { print l "\t" f "\t" clean(r) }
    # The value of <k> on line s in the tolerant spelling, or the sentinel
    # "\001" when the line is not a line of <k>. A key with nothing after its
    # colon is present with an empty value: a recipe written as a fenced
    # block under `**검증 레시피**:` is the canonical example.
    function keyval(s, k,   r) {
      sub(/^- /, "", s); r = s; sub(/[ \t\r]+$/, "", r)
      if (r == "**" k "**:" || r == k ":") return ""
      if (index(s, "**" k "**: ") == 1) return trim(substr(s, length(k) + 7))
      if (index(s, k ": ") == 1) return trim(substr(s, length(k) + 3))
      return "\001"
    }
    function inset(v, set) { return index(set, "|" v "|") > 0 }
    function anchor_ok(part,   a, h, c) {
      a = substr(part, length("§") + 1)
      for (h in heads) {
        if (index(a, h) != 1) continue
        c = substr(a, length(h) + 1, 1)
        if (c == "" || index(" ,.;:()/·", c) > 0) return 1
      }
      return 0
    }
    NR == FNR { raw[FNR] = $0; next }
    { dl[FNR] = $0; nl = FNR }
    END {
      req = "주장|분류|잔여 사유|차단 사유|검증 레시피|기대 결과|실패 시 영향|검증 등급"
      nreq = split(req, rk, "|")
      v["분류"] = "|정적 사실|실행 측정|외부 환경|행동 가설|미니 구현|"
      v["잔여 사유"] = "|구현 필요|검증 차단|예산 소진|분류 제외|"
      v["검증 등급"] = "|구현 시 검증|검증됨(통과)|반증됨(실패)|검증불가(드리프트)|"
      v["차단 부류"] = "|코드-부재|사람-환경|외부-준비|"
      v["실행 주의"] = "|유료/외부 변이|머신 상태 변이|장시간(>10분)|파괴적|"
      v["반증 시 처리"] = "|재수렴|파킹|"
      v["검증 시점"] = ""
      term = "|검증됨(통과)|반증됨(실패)|검증불가(드리프트)|"
      # Headings of the whole document, outside fences, for anchor resolution:
      # the text, and for `<label>. <title>` the label alone and the label
      # after its parent `##` heading.
      sec = ""; insec = 0; secseen = 0
      for (i = 1; i <= nl; i++) {
        s = dl[i]
        if (s ~ /^#{1,4} /) {
          h = s; sub(/^#+ /, "", h); h = trim(h)
          if (h != "") heads[h] = 1
          if (s ~ /^## /) sec = h
          if (match(h, /^[A-Z]?[0-9]+(\.[0-9]+)*\.? /)) {
            lab = substr(h, 1, RLENGTH - 1); sub(/\.$/, "", lab)
            heads[lab] = 1
            if (sec != "" && s !~ /^## /) heads[sec " " lab] = 1
          }
        }
        if (s ~ /^(- )?(\*\*검증 등급\*\*|검증 등급): 미검증[ \t]*$/ || index(s, "[검증 등급: 미검증]") > 0)
          emit("문서", "검증 등급", "저장 금지 토큰 `미검증` (" i " 행)")
      }
      # The first `## 구현 시 검증 항목` section: owner[i] is the item a line
      # belongs to, 0 for the preamble and for lines under a bad sub-heading.
      ni = 0; cur = 0
      for (i = 1; i <= nl; i++) {
        s = dl[i]
        if (s ~ /^## /) {
          if (insec) break
          if (s == "## 구현 시 검증 항목") { insec = 1; secseen = 1 }
          continue
        }
        if (!insec) continue
        if (s ~ /^#{3,6} /) {
          if (match(s, /^### R[0-9]+\.( |$)/)) {
            ni++; cur = ni
            lab = substr(s, 5, RLENGTH - 4); sub(/\.( )?$/, "", lab)
            ilab[ni] = lab
            if (lab in seen) emit(lab, "표제", "라벨이 겹침")
            seen[lab] = 1
            if (index(raw[i], "/tmp") > 0) emit(lab, "표제", "`/tmp` 글자가 있음 (" i " 행)")
          } else {
            cur = 0
            emit("문서", "표제", "「" trim(s) "」 이 `### R<n>.` 꼴이 아님")
          }
          continue
        }
        owner[i] = cur
      }
      for (k = 1; k <= ni; k++) {
        lab = ilab[k]
        delete have
        for (i = 1; i <= nl; i++) {
          if (!((i in owner) && owner[i] == k)) continue
          s = dl[i]
          if (index(raw[i], "/tmp") > 0) emit(lab, "본문", "`/tmp` 글자가 있음 (" i " 행)")
          for (j = 1; j <= nreq; j++) {
            x = keyval(s, rk[j]); if (x == "\001") continue
            have[rk[j]] = 1
          }
          for (f in v) {
            x = keyval(s, f); if (x == "\001") continue
            if (f == "검증 시점") {
              if (x != "구현 전" && x != "구현 후" && x !~ /^구현 중\(.+\)$/)
                emit(lab, f, "닫힌 어휘 밖의 값 「" x "」")
            } else if (!inset(x, v[f])) {
              emit(lab, f, "닫힌 어휘 밖의 값 「" x "」")
            } else if (f == "차단 부류") {
              print "@cls\t" lab "\t" x
            }
            if (f == "검증 등급" && inset(x, term)) {
              nx = (i + 1 <= nl) ? dl[i + 1] : ""
              if (keyval(nx, "구현 시 검증 기록") == "\001")
                emit(lab, f, "끝 등급 「" x "」 바로 뒤에 `구현 시 검증 기록` 줄이 없음")
            }
          }
          x = keyval(s, "실패 시 영향")
          if (x != "\001" && index(x, "§") == 1) {
            np = split(x, part, /[ \t]*[,，][ \t]*/)
            for (j = 1; j <= np; j++) {
              if (index(part[j], "§") != 1) continue
              if (!anchor_ok(part[j]))
                emit(lab, "실패 시 영향", "앵커 「" part[j] "」 가 문서의 표제로 풀리지 않음")
            }
          }
        }
        for (j = 1; j <= nreq; j++)
          if (!(rk[j] in have)) emit(lab, rk[j], "필수 필드 없음")
      }
      if (!secseen) print "@none"
    }
  ' "$doc" -) || { echo "residual_items_malformed: 판독 실패 — $doc" >&2; return 2; }
  case "$out" in *'@none'*) return 0 ;; esac
  cls_lines=$(printf '%s\n' "$out" | grep '^@cls	' || true)
  out=$(printf '%s\n' "$out" | grep -v '^@cls	' || true)
  if [ -n "$cls_lines" ]; then
    while IFS='	' read -r _ label cls; do
      [ -n "$label" ] || continue
      [ "$(residual_item_block_class "$doc" "$label")" = "$cls" ] && continue
      out="${out:+$out
}${label}	차단 부류	차단 부류 「${cls}」 가 잔여 사유 「$(residual_item_value "$doc" "$label" '잔여 사유')」 와 짝이 맞지 않음"
    done <<<"$cls_lines"
  fi
  n=$(printf '%s' "$out" | grep -c . || true)
  [ "$n" -gt 0 ] || return 0
  printf '%s\n' "$out"
  return 1
}

# ---------------------------------------------------------------------------
# residual_share_missing <doc> <segment> [<halt dir>] [<plan file>]
#
# The verbatim `### R<n>` headings of `## 구현 시 검증 항목` that are this
# segment's share and still carry no result line: the grade still reads
# `구현 시 검증` and no `**구현 시 검증 기록**` line follows it. Empty output
# means nothing is missing. Shared with the gate, which reads it at the end of
# an implement stage's process B; the driver mirrors it.
#
# THE SHARE. One implement slice owns every item. Two or more share them by
# each slice's `**잔여 항목**`; a slice without the field, or with `없음`, owns
# nothing, so an older document sliced before the field existed is never held
# on items nobody assigned. A document with no declaration is one segment's
# work on the router, which plans a single segment for it, and that segment
# owns every item; when this run's ledger has two or more `segment` rows the
# segments came from a planner the document did not instruct, nothing says
# which items are whose, and no segment owns any.
#
# WHAT IS LEFT OUT is what an unattended implement stage does not run itself, so
# counting it would only ever end at the continuation cap:
#   - an item carrying `실행 주의`;
#   - an item whose `검증 시점` is `구현 후`;
#   - an (e) `미니 구현` item, whose recipe needs its own worktree;
#   - an item a `좌석 실행` halt record of this segment handed to the seat
#     (`**좌석 실행 항목**`);
#   - an (c) `외부 환경` item the stage's own plan left unrun. Whether every act
#     of a (c) recipe is a read cannot be decided from the document's bytes, so
#     the stage says it: the implement skill has its plan carry one line
#     `미실행 잔여: R<n>, …` naming the (c) probes it left unrun, and only that
#     line excuses a (c) item. Each label is compared whole, so `R1` does not
#     excuse `R12`; a label on the line that is not a (c) item excuses nothing,
#     so the plan cannot widen the exclusions the document's bytes decide.
# ---------------------------------------------------------------------------
residual_share_missing() {
  local doc="$1" seg="$2" hdir="${3:-}" plan="${4:-}" mode=all share="" seats="" cunrun="" f
  [ -n "$doc" ] && [ -f "$doc" ] || return 0
  local nslice; nslice=$(implement_slice_count "$doc")
  if [ "$nslice" -ge 2 ]; then
    mode=list
    share=$(slice_residual_headings "$doc" "$seg")
    [ -n "$share" ] || return 0
  elif [ "$nslice" = "0" ] && [ "$(run_segment_ids 2>/dev/null | grep -c .)" -ge 2 ]; then
    return 0
  fi
  if [ -n "$hdir" ] && [ -d "$hdir" ]; then
    for f in "$hdir/$seg.md" "$hdir/$seg#"*.md; do
      [ -f "$f" ] || continue
      seats="$seats $(sed -n 's/^\*\*좌석 실행 항목\*\*: *//p' "$f" | tr ',' ' ')"
    done
  fi
  if [ -n "$plan" ] && [ -f "$plan" ]; then
    cunrun=$(sed -n 's/^미실행 잔여: *//p' "$plan" | tr ',' ' ')
  fi
  defenced "$doc" | RSM_MODE="$mode" RSM_SHARE="$share" RSM_SEATS=" $seats " RSM_CUNRUN=" $cunrun " awk '
    function trim(s) { sub(/[ \t\r]+$/, "", s); return s }
    function flush() {
      if (head == "") return
      if (ENVIRON["RSM_MODE"] == "list" && !(head in mine)) return
      if (!pending || noted || caution || after || mini) return
      if (label != "" && index(ENVIRON["RSM_SEATS"], " " label " ")) return
      if (label != "" && ext && index(ENVIRON["RSM_CUNRUN"], " " label " ")) return
      print head
    }
    BEGIN {
      n = split(ENVIRON["RSM_SHARE"], s, "\n")
      for (i = 1; i <= n; i++) if (s[i] != "") mine[trim(s[i])] = 1
    }
    /^## / { if (inr) { flush(); head = ""; inr = 0 } }
    $0 == "## 구현 시 검증 항목" { inr = 1; next }
    !inr { next }
    /^### / {
      flush()
      head = trim($0); label = ""
      if (match(head, /^### R[0-9]+/)) label = substr(head, 5, RLENGTH - 4)
      pending = noted = caution = after = mini = ext = 0
      next
    }
    /^(- )?(\*\*검증 등급\*\*|검증 등급): 구현 시 검증$/ { pending = 1; next }
    /^(- )?(\*\*구현 시 검증 기록\*\*|구현 시 검증 기록): / { noted = 1; next }
    /^(- )?(\*\*실행 주의\*\*|실행 주의): / { caution = 1; next }
    /^(- )?(\*\*검증 시점\*\*|검증 시점): 구현 후[ \t]*$/ { after = 1; next }
    /^(- )?(\*\*분류\*\*|분류): 미니 구현[ \t]*$/ { mini = 1; next }
    /^(- )?(\*\*분류\*\*|분류): 외부 환경[ \t]*$/ { ext = 1; next }
    END { if (inr) flush() }
  '
}

implement_process_b() {
  # implement_process_b — reads one key's `stage-result` and `재계획` rows on
  # stdin, interleaved in ledger order, and answers 0 when an implement row
  # carrying `plan_sha256=` stands after the last `종류=reconverge` row and the
  # last `재계획` row: the dispatch these rows come BEFORE is process B. A plan
  # older than a re-convergence or a re-plan is void, as the implement skill's
  # phase resolution says, so the next dispatch is process A again. A `재계획`
  # row is a sibling's re-convergence carried onto this key: the document moved
  # under a plan another segment's re-convergence did not touch.
  # The driver's own rows carry no `종류`; an `S4` row is its implement row.
  # A re-convergence row carrying `차단=파견 전` is a size block written before
  # any session read the document: nothing was edited, so it voids no plan.
  awk '
    /종류=reconverge( |$)/ && !/\| 차단=파견 전( |$)/ { b = 0; next }
    index($0, "- `재계획`") == 1 { b = 0; next }
    /plan_sha256=/ && (/종류=implement( |$)/ || /\| 스테이지=S4 \|/) { b = 1 }
    END { exit (b ? 0 : 1) }
  '
}

residual_unmet_message() {
  # residual_unmet_message <missing headings> — the unmet predicate a
  # continuation names when this segment's result lines are what is missing.
  # The headings go in verbatim, so the stage can find each item by them.
  printf '자기 몫 잔여 검증 항목의 결과 줄(W1 뒤집기·W2 메모)이 없다 — %s' \
    "$(printf '%s\n' "$1" | awk 'NF { printf "%s「%s」", (n++ ? ", " : ""), $0 }')"
}

# ---------------------------------------------------------------------------
# unresolved_closure_pending <doc> <segment>
#
# The headings of the `## 미해결 이슈 / 트레이드오프` entries that are open
# decisions this segment must not plan over: entries whose `상태` is not `해결`
# and that read `구현 전 결정` reaching <segment>. One heading per line, in
# document order; empty output means nothing blocks the plan. Shared with the
# gate (`unclosed-decisions`, its stage-result row and its unmet text). The
# contract it reads is `skills/_common/unresolved-closure.md`, section
# "## 판독 문법".
#
# FAIL CLOSED. An empty document argument (a run with no document) prints
# nothing. A document that is named but missing, unreadable or carries an
# unclosed fence prints one line `문서 판독 불가 — <reason>`, which reaches
# every segment. Within an entry, a missing or out-of-vocabulary
# `**구현 처분**`, a `구현 재량` without `**재량 기준**` and a `구현 전 결정`
# without `**닿는 슬라이스**` all read `구현 전 결정 · 전체`, and so does an
# entry whose `골격급` is `예` or whose `사유` starts with `감사 합성 요구` or
# `베이스 계약 변경 필요`, whatever its `**구현 처분**` says.
#
# THE SECTION is the last `## ` heading matching `미해결\s+이슈`, up to the next
# `## `. Its entries are `### ` blocks, read by their fields, and table rows,
# whose heading is the first cell: a row whose `상태` column reads `해결` is
# skipped and every other row reads `구현 전 결정 · 전체`. Any other line —
# `없음`, a guidance line — is no entry.
#
# A `상태` value, in a field or a table cell, reads `해결` when it is `해결` or
# `해결됨` alone, or followed by `—`, `·` or `(` after optional blanks: writers
# leave a note on the same line (`해결 — <메모>`). `해결 대기` and every other
# value stay open.
#
# THE SEGMENT is a slice id of `## 구현 슬라이싱`. `**닿는 슬라이스**` naming
# an id the document has no `### 슬라이스 <id>` for reads `전체`, and so does
# every entry of a document with no slicing section.
#
# THE VALUES MODE (a third argument `values`) reads the same section with the
# same field grammar, but prints every entry, open or closed, reaching the
# segment or not: one line `<kind>\t<heading>\t<상태>\t<사유>\t<골격급>` per
# entry in document order, where <kind> is `블록` for a `### ` block and `표`
# for a table row (whose `사유` and `골격급` cannot be read and print empty).
# The gate's check of a seat-adopted decision draft reads it, so the two
# readings of an entry never part. Without the third argument the output is
# the headings above, unchanged.
# ---------------------------------------------------------------------------
unresolved_closure_pending() {
  local doc="${1:-}" seg="${2:-}" mode="${3:-}" ids="" sliced=0
  [ -n "$doc" ] || return 0
  if [ ! -f "$doc" ]; then printf '문서 판독 불가 — 파일이 없다: %s\n' "$doc"; return 0; fi
  if [ ! -r "$doc" ]; then printf '문서 판독 불가 — 읽을 수 없다: %s\n' "$doc"; return 0; fi
  if fence_unclosed "$doc"; then printf '문서 판독 불가 — 코드 울타리가 닫히지 않았다: %s\n' "$doc"; return 0; fi
  if slicing_present "$doc"; then
    sliced=1
    ids=$(slice_ids "$doc" | tr '\n' ' ' || true)
  fi
  defenced "$doc" | UCP_SEG="$seg" UCP_IDS=" $ids " UCP_SLICED="$sliced" UCP_MODE="$mode" awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function field(line, key,   s, v) {
      s = line; sub(/^- /, "", s)
      if (index(s, "**" key "**:") == 1) return "\001" trim(substr(s, length(key) + 6))
      # `**상태: 해결** — <메모>` bolds the key and the value together.
      if (index(s, "**" key ":") == 1) { v = trim(substr(s, length(key) + 4)); sub(/\*\*/, "", v); return "\001" trim(v) }
      if (index(s, key ":") == 1) return "\001" trim(substr(s, length(key) + 2))
      return ""
    }
    # reaches(list) — 1 when a `**닿는 슬라이스**` value reaches this segment.
    function reaches(v,   n, part, i, id) {
      if (ENVIRON["UCP_SLICED"] != "1" || v == "" || v == "전체") return 1
      n = split(v, part, /[,，]/)
      for (i = 1; i <= n; i++) {
        id = trim(part[i])
        if (id == "" || !index(ENVIRON["UCP_IDS"], " " id " ")) return 1
      }
      for (i = 1; i <= n; i++) if (trim(part[i]) == ENVIRON["UCP_SEG"]) return 1
      return 0
    }
    function resolved(s) { return (s ~ /^해결(됨)?[ \t]*(—|·|\(|$)/) }
    function flush(   forced, touch) {
      if (head == "") return
      if (ENVIRON["UCP_MODE"] == "values") {
        out[++nout] = "블록\t" head "\t" state "\t" reason "\t" skel
        head = ""; return
      }
      if (hasstate && resolved(state)) { head = ""; return }
      forced = (skel == "예" || index(reason, "감사 합성 요구") == 1 || index(reason, "베이스 계약 변경 필요") == 1)
      if (!forced && disp == "구현 무관") { head = ""; return }
      if (!forced && disp == "구현 재량" && hascrit && crit != "") { head = ""; return }
      touch = ""
      if (disp == "구현 전 결정" || forced) touch = slices
      if (!(disp == "구현 전 결정" || forced) || !hasslices) touch = ""
      if (reaches(touch)) out[++nout] = head
      head = ""
    }
    # A table row: its heading is the first cell; the header row names the
    # columns and the separator row is skipped.
    function table_row(line,   n, cell, i, first, st) {
      n = split(line, cell, "|")
      if (!intable) {
        intable = 1; statecol = 0
        for (i = 2; i < n; i++) if (trim(cell[i]) == "상태" || trim(cell[i]) == "**상태**") statecol = i
        return
      }
      if (line ~ /^\|[ \t:|-]+\|?[ \t]*$/) return
      first = trim(cell[2]); if (first == "") return
      st = (statecol ? trim(cell[statecol]) : "")
      gsub(/\*\*/, "", st)
      if (ENVIRON["UCP_MODE"] == "values") { out[++nout] = "표\t" first "\t" st "\t\t"; return }
      if (resolved(st)) return
      if (reaches("")) out[++nout] = first
    }
    /^## / {
      if (inr) { flush(); inr = 0 }
      if ($0 ~ /미해결[ \t]+이슈/) { inr = 1; nout = 0; split("", out); head = ""; intable = 0 }
      next
    }
    !inr { next }
    /^### / {
      flush(); intable = 0
      head = trim($0)
      disp = crit = slices = skel = reason = state = ""
      hasstate = hascrit = hasslices = hasdisp = 0
      next
    }
    /^[ \t]*\|/ { if (head == "") { table_row(trim($0)) } ; next }
    { if (head == "") intable = 0 }
    head == "" { next }
    {
      v = field($0, "상태");         if (v != "" && !hasstate) { hasstate = 1; state = substr(v, 2); gsub(/\*\*/, "", state); next }
      v = field($0, "구현 처분");     if (v != "" && !hasdisp) { hasdisp = 1; disp = substr(v, 2); next }
      v = field($0, "재량 기준");     if (v != "" && !hascrit) { hascrit = 1; crit = substr(v, 2); next }
      v = field($0, "닿는 슬라이스"); if (v != "" && !hasslices) { hasslices = 1; slices = substr(v, 2); next }
      v = field($0, "골격급");        if (v != "" && skel == "") { skel = substr(v, 2); next }
      v = field($0, "사유");          if (v != "" && reason == "") { reason = substr(v, 2); next }
    }
    END {
      if (inr) flush()
      for (i = 1; i <= nout; i++) print out[i]
    }
  '
}

# unresolved_closure_fields <doc> <heading> — one TAB-separated line
# `<추천 답>\t<추천 근거>\t<닿는 슬라이스>` for one heading
# `unresolved_closure_pending` printed, read from that entry's block in the same
# section and with the same key forms. A missing recommendation reads
# `(없음)`, a missing `**닿는 슬라이스**` reads `전체`, and a table row (whose
# heading is its first cell) reads `(없음)\t(없음)\t전체`. A tab inside a value
# becomes a space. Prints nothing for an empty document argument.
unresolved_closure_fields() {
  local doc="${1:-}" want="${2:-}"
  [ -n "$doc" ] && [ -r "$doc" ] || return 0
  defenced "$doc" | UCF_WANT="$want" awk '
    function trim(s) { sub(/^[ \t\r]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
    function field(line, key,   s, v) {
      s = line; sub(/^- /, "", s)
      if (index(s, "**" key "**:") == 1) return "\001" trim(substr(s, length(key) + 6))
      if (index(s, "**" key ":") == 1) { v = trim(substr(s, length(key) + 4)); sub(/\*\*/, "", v); return "\001" trim(v) }
      if (index(s, key ":") == 1) return "\001" trim(substr(s, length(key) + 2))
      return ""
    }
    function flush() {
      if (cur) { ra = a; rb = b; rc = c; found = 1 }
      cur = 0
    }
    /^## / {
      if (inr) flush()
      inr = ($0 ~ /미해결[ \t]+이슈/)
      if (inr) { found = 0; ra = rb = rc = "" }
      next
    }
    !inr { next }
    /^### / {
      flush()
      cur = (trim($0) == ENVIRON["UCF_WANT"])
      a = b = c = ""
      next
    }
    !cur { next }
    {
      v = field($0, "추천 답");       if (v != "" && a == "") { a = substr(v, 2); next }
      v = field($0, "추천 근거");     if (v != "" && b == "") { b = substr(v, 2); next }
      v = field($0, "닿는 슬라이스"); if (v != "" && c == "") { c = substr(v, 2); next }
    }
    END {
      if (inr) flush()
      if (!found) { ra = rb = rc = "" }
      gsub(/\t/, " ", ra); gsub(/\t/, " ", rb); gsub(/\t/, " ", rc)
      printf "%s\t%s\t%s\n", (ra == "" ? "(없음)" : ra), (rb == "" ? "(없음)" : rb), (rc == "" ? "전체" : rc)
    }
  '
}

# unclosed_unmet_message <pending headings> — the unmet predicate a
# continuation names when open decisions are what block the plan. The headings
# go in verbatim, so the stage can name each entry in its halt record.
unclosed_unmet_message() {
  printf '닫히지 않은 결정 항목이 있어 계획을 받을 수 없다 — %s; 정지 기록을 쓰라' \
    "$(printf '%s\n' "$1" | awk 'NF { printf "%s「%s」", (n++ ? ", " : ""), $0 }')"
}

# ---------------------------------------------------------------------------
# unresolved_closure_verdict <class> <process b 0|1> <doc> <segment>
#
# What an implement attempt's row owes the open decisions of its segment. When
# the attempt was process A and `unresolved_closure_pending` is not empty, the
# plan it may have emitted is not admitted: prints two lines — the class the
# row carries (`공허한 성공` when the class was `정상 완료`, any other class
# unchanged) and the first pending heading, the signature's clue — and returns
# 0. The caller then drops the plan digest, the one the plan-file fallback
# yields included, and moves the plan file aside (`unresolved_plan_suppress`).
# Otherwise prints nothing and returns 1.
#
# The overwrite comes AFTER the class is decided, never inside the chain that
# decides it: a halt the stage wrote stays `의도된 park`, and a crash, a refusal
# or a limit stays what it was. Every place that writes `plan_sha256` on an
# implement row calls this — the driver's first S4 attempt, `continue_attempt`
# and the gate's stage-result row.
# ---------------------------------------------------------------------------
unresolved_closure_verdict() {
  local class="$1" procb="$2" doc="$3" seg="$4" pending
  [ "$procb" != "1" ] || return 1
  pending=$(unresolved_closure_pending "$doc" "$seg")
  [ -n "$pending" ] || return 1
  [ "$class" != "정상 완료" ] || class='공허한 성공'
  printf '%s\n%s\n' "$class" "${pending%%$'\n'*}"
}

# unresolved_plan_suppress <run dir> <segment> — move a suppressed attempt's
# `<segment>.plan.md` to `<segment>.plan.md.suppressed`, so neither the
# driver's nor the gate's plan-file fallback reads a plan written before the
# decision was made.
unresolved_plan_suppress() {
  [ -f "$1/$2.plan.md" ] || return 0
  mv -f "$1/$2.plan.md" "$1/$2.plan.md.suppressed"
}

# halt_step_is_unclosed_decision <halt record> — 0 when the record's whole
# `**스텝**` value is exactly `Step 1 CFI-U3 BT-STOP — 미결 결정`: the halt an
# implement stage writes when open decisions reach its segment, which a person
# answers — or the seat, only by adopting the record's `**결정 초안**` with
# `초안 그대로=예` once the gate's check of the draft passed. The whole value is
# compared, never a cut at the first ` — `.
halt_step_is_unclosed_decision() {
  [ -f "$1" ] || return 1
  [ "$(sed -n '/^\*\*스텝\*\*: */{s///;s/[[:space:]]*$//;p;q;}' "$1")" = "Step 1 CFI-U3 BT-STOP — 미결 결정" ]
}

# halt_step_is_kept_drift <halt record> — 0 when the record is a kept-drift
# stop: the halt an implement stage writes, as `Step 2 CFI-U3 BT-STOP — 사람 둔
# 어긋남`, when a screen slice meets a drift line the person left `문서대로 둠`,
# and which only a person answers. The record's first `**스텝**` value is read
# normalized: every whitespace character is removed — the `[:space:]` class
# under `LC_ALL=C` and the Unicode spaces U+00A0, U+1680, U+2000–U+200A,
# U+2028, U+2029, U+202F, U+205F and U+3000, cut as UTF-8 byte sequences so
# the reading does not depend on the locale — each of `—`, `–`, `‒`, `―` and
# `−` becomes `-`, and the value is a kept-drift stop when `CFI-U3BT-STOP`
# stands in it with `사람둔어긋남` after it, whatever trails. The reading is
# wide on purpose: a record spelled slightly off (a tail, an en dash, doubled
# spaces) is still read as person-only, so the person's `문서대로 둠` is never
# overturned without a person. Reading too wide costs one more question to a
# person; reading too narrow lets the shift or the seat answer it.
halt_step_is_kept_drift() {
  [ -f "$1" ] || return 1
  local v u
  v=$(sed -n '/^\*\*스텝\*\*: */{s///;p;q;}' "$1")
  for u in $'\xc2\xa0' $'\xe1\x9a\x80' $'\xe2\x80\x80' $'\xe2\x80\x81' \
    $'\xe2\x80\x82' $'\xe2\x80\x83' $'\xe2\x80\x84' $'\xe2\x80\x85' \
    $'\xe2\x80\x86' $'\xe2\x80\x87' $'\xe2\x80\x88' $'\xe2\x80\x89' \
    $'\xe2\x80\x8a' $'\xe2\x80\xa8' $'\xe2\x80\xa9' $'\xe2\x80\xaf' \
    $'\xe2\x81\x9f' $'\xe3\x80\x80'; do
    v=${v//"$u"/}
  done
  v=$(printf '%s' "$v" | LC_ALL=C tr -d '[:space:]')
  for u in '—' '–' '‒' '―' '−'; do
    v=${v//"$u"/-}
  done
  case "$v" in *CFI-U3BT-STOP*사람둔어긋남*) return 0 ;; esac
  return 1
}

# `슬라이스 수` is a CHECKSUM, not an input: it is derived from the count of
# blocks whose cutpoint index is at or above `PR`, so the two cannot disagree.
# A mismatch means the declaration was truncated or misnumbered, which is worth
# stopping for.
slicing_pr_count() {
  local doc="$1" id c n=0
  for id in $(slice_ids "$doc"); do
    c=$(cutpoint_index "$(slice_field "$doc" "$id" '절단점')" 2>/dev/null) || continue
    [ "$c" -ge "$(cutpoint_index PR)" ] && n=$((n + 1))
  done
  printf '%s' "$n"
}

# ---------------------------------------------------------------------------
# THE TWO DEPENDENCY KINDS OF A SLICE. `**선행**` is the implementation
# predecessor: the slice is cut from a base its predecessor has already landed
# on. `**머지 순서**` is the second kind: the slice may be built and reviewed
# while its predecessor still runs, and only its merge waits for the
# predecessor's landing. A block that carries a `**머지 순서**` line, `없음`
# included, is a block of the new grammar; a frozen document has none and reads
# exactly as before, every `선행` meaning what it always meant.
#
# THE DEFECTS BELOW ARE SHARED WITH THE GATE CHARACTER FOR CHARACTER. The gate
# sources this file and prints `slicing_order_defects`' lines itself, so the
# driver's validator and the gate's name the same defect in the same bytes
# without a second copy of the wording.
# ---------------------------------------------------------------------------
slice_decl_files() {
  # slice_decl_files <doc> <id> — the declared files, one per line, backticks
  # and the outer whitespace gone.
  slice_field "$1" "$2" '선언 파일' | tr ',' '\n' | tr -d '`' \
    | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | { grep -v '^$' || true; }
}

slice_reason_keys() {
  # slice_reason_keys <doc> <id> — the reason fields a new-grammar block has to
  # carry, one per line: `선행 사유` for a `선행` that is not `없음`, `머지 순서
  # 사유` for a `머지 순서` that is not `없음`. Nothing for an old-grammar block,
  # which a frozen document must still pass.
  local mo
  mo=$(slice_field "$1" "$2" '머지 순서')
  [ -n "$mo" ] || return 0
  [ -z "$(dep_tokens "$(slice_field "$1" "$2" '선행')")" ] || printf '%s\n' '선행 사유'
  [ -z "$(dep_tokens "$mo")" ] || printf '%s\n' '머지 순서 사유'
}

slice_chain_tokens() {
  # slice_chain_tokens <doc> <id> — `선행 ∪ 머지 순서` of the slice, without
  # repeats, `선행` first.
  local t out=" "
  for t in $(dep_tokens "$(slice_field "$1" "$2" '선행')") $(dep_tokens "$(slice_field "$1" "$2" '머지 순서')"); do
    case "$out" in *" $t "*) : ;; *) out="$out$t " ;; esac
  done
  out=${out# }
  printf '%s' "${out% }"
}

slice_chain_reach() {
  # slice_chain_reach <doc> <ids...> — every declared slice reachable from the
  # given ids through `선행 ∪ 머지 순서`, the given ids included, space-separated.
  # A token naming no declared slice is not followed: it has no edges.
  local doc="$1" todo seen=" " d all
  shift
  all=" $(slice_ids "$doc" | tr '\n' ' ') "
  todo="$*"
  while [ -n "$todo" ]; do
    d=${todo%% *}
    case "$todo" in *" "*) todo=${todo#* } ;; *) todo="" ;; esac
    [ -n "$d" ] || continue
    case "$all" in *" $d "*) : ;; *) continue ;; esac
    case "$seen" in *" $d "*) continue ;; esac
    seen="$seen$d "
    todo="${todo:+$todo }$(slice_chain_tokens "$doc" "$d")"
  done
  seen=${seen# }
  printf '%s' "${seen% }"
}

slice_files_overlap() {
  # slice_files_overlap <doc> <S> <T> — the first declared path of S that
  # shares a prefix with one of T's, the shorter of the two printed; nothing
  # when the two sets are prefix-disjoint. The same prefix match
  # `gate_fileset_escape` uses to judge whether a path is covered.
  #
  # One pair is not an overlap: both elements exactly `changelog.d/`. Each
  # slice adds there only its own top-level release note fragment, named by
  # its branch slug, so the files differ by name and never conflict as text.
  # The exception is that bare element alone — `changelog.d/archive/`, a
  # particular fragment file, or any path outside `changelog.d/` against
  # either side still overlaps by the prefix match.
  local p q
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    while IFS= read -r q; do
      [ -n "$q" ] || continue
      [ "$p" = "changelog.d/" ] && [ "$q" = "changelog.d/" ] && continue
      case "$q" in "$p"|"$p"*) printf '%s' "$p"; return 0 ;; esac
      case "$p" in "$q"*) printf '%s' "$q"; return 0 ;; esac
    done <<EOF
$(slice_decl_files "$1" "$3")
EOF
  done <<EOF
$(slice_decl_files "$1" "$2")
EOF
  return 0
}

slicing_order_defects() {
  # slicing_order_defects <doc> — the slice-owned defects of the merge-order
  # kind, one line per defect, every slice to the end: a token in both lists,
  # a `머지 순서` token naming a slice declared at or after its own block, and
  # a declared file shared with a slice the closure puts out of reach.
  #
  # THE CLOSURE, NOT THE PAIR. M(S) is every slice reachable from S through
  # `선행 ∪ 머지 순서`; P(S) is every slice reachable along a path whose first hop
  # is `선행`. A slice in P(S) lands before S is cut, so S's base already holds
  # it; a slice in M(S) \ P(S) lands after S is cut and before S merges, which
  # is a change S never saw. S's declared files have to be prefix-disjoint from
  # all of those, and no file is exempt: a generated index or a version file
  # merged from two bases conflicts, or merges a combination nobody read. The
  # one pair `slice_files_overlap` does not count is two bare `changelog.d/`
  # elements, where each slice adds only its own differently named fragment.
  #
  # A `선행` token naming a later slice is not a defect: no such ordering rule
  # was ever written for `선행`, and adding one now would park frozen documents.
  # A token naming no declared slice is not a slice-owned defect either; it has
  # no owner, and the run-scope check that already refuses one for `선행`
  # refuses it for both lists.
  local doc="$1" ids id t pre mo before=" " all m p d o
  ids=$(slice_ids "$doc")
  all=" $(printf '%s' "$ids" | tr '\n' ' ') "
  for id in $ids; do
    pre=$(dep_tokens "$(slice_field "$doc" "$id" '선행')")
    mo=$(dep_tokens "$(slice_field "$doc" "$id" '머지 순서')")
    for t in $mo; do
      case " $pre " in
        *" $t "*) printf '슬라이스 %s: 머지 순서 토큰이 선행에도 있음 — 슬라이스 %s\n' "$id" "$t" ;;
      esac
      case "$all" in *" $t "*) : ;; *) continue ;; esac
      case "$before" in
        *" $t "*) : ;;
        *) printf '슬라이스 %s: 머지 순서 토큰이 뒤에 선언된 슬라이스를 가리킴 — 슬라이스 %s\n' "$id" "$t" ;;
      esac
    done
    before="$before$id "
    m=" $(slice_chain_reach "$doc" $pre $mo) "
    p=" $(slice_chain_reach "$doc" $pre) "
    for d in $ids; do
      [ "$d" != "$id" ] || continue
      case "$m" in *" $d "*) : ;; *) continue ;; esac
      case "$p" in *" $d "*) continue ;; esac
      o=$(slice_files_overlap "$doc" "$id" "$d")
      [ -z "$o" ] || printf '슬라이스 %s: 머지 순서 선언 파일 겹침 「%s」 — 슬라이스 %s\n' "$id" "$o" "$d"
    done
  done
  return 0
}

slice_label_ack_checks() {
  # slice_label_ack_checks <doc> <id> — the checks the slice's optional
  # `라벨 인정` field names, one per line, an element's enclosing backticks
  # gone; nothing for a missing field or `없음`. Returns 1, printing nothing,
  # when the value breaks the grammar: elements joined by a comma and one
  # space, none empty, none with whitespace around it, no `|`, and `없음`
  # never beside a check name.
  local v rest e out=""
  v=$(slice_field "$1" "$2" '라벨 인정')
  [ -n "$v" ] && [ "$v" != "없음" ] || return 0
  case "$v" in *'|'*) return 1 ;; esac
  rest="$v, "
  while [ -n "$rest" ]; do
    e=${rest%%, *}
    rest=${rest#*, }
    case "$e" in *,*) return 1 ;; esac
    case "$e" in '`'?*'`') e=${e#?}; e=${e%?} ;; esac
    case "$e" in ''|[[:space:]]*|*[[:space:]]|*'`'*|없음) return 1 ;; esac
    out="$out$e
"
  done
  printf '%s' "$out"
}

slicing_label_ack_defects() {
  # slicing_label_ack_defects <doc> — the slice-owned defects of the `라벨 인정`
  # field, one line per defect, every slice to the end: a value that breaks the
  # grammar, and a check the field names that no `라벨 인정` row of the slice's
  # target names. The target is the one whose `원격 슬러그` is the slice's `레포`;
  # a slug no target carries has no rows, so every check it names is a defect.
  # The comparison is exact, element against the row's `체크`.
  local doc="$1" id cks al rows c
  for id in $(slice_ids "$doc"); do
    if ! cks=$(slice_label_ack_checks "$doc" "$id"); then
      printf "슬라이스 %s: 라벨 인정 값이 문법에 맞지 않음 — '%s'\n" "$id" "$(slice_field "$doc" "$id" '라벨 인정')"
      continue
    fi
    [ -n "$cks" ] || continue
    al=$(alias_for_slug "$(slice_field "$doc" "$id" '레포' | tr -d '`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" 2>/dev/null) || al=""
    rows=""
    [ -z "$al" ] || rows=$(manifest_label_ack_checks "$al")
    while IFS= read -r c; do
      [ -n "$c" ] || continue
      case "
$rows
" in
        *"
$c
"*) : ;;
        *) printf "슬라이스 %s: 라벨 인정 체크가 대상 '%s' 의 「라벨 인정」 행에 없음 — %s\n" "$id" "${al:-?}" "$c" ;;
      esac
    done <<EOF
$cks
EOF
  done
  return 0
}

slicing_slice_defects() {
  # slicing_slice_defects <doc> — every defect a single slice owns, in the
  # driver's wording: a missing reason field, then the `라벨 인정` defects,
  # then the merge-order defects. The driver parks the owner and what reaches
  # it, and plans the rest.
  local doc="$1" id f
  for id in $(slice_ids "$doc"); do
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      [ -n "$(slice_field "$doc" "$id" "$f")" ] || printf "슬라이스 %s: 필수 필드 '%s' 없음\n" "$id" "$f"
    done <<EOF
$(slice_reason_keys "$doc" "$id")
EOF
  done
  slicing_label_ack_defects "$doc"
  slicing_order_defects "$doc"
}

# Field completeness. Six are required of every block; three more are required
# only when the block declares an apply.
#
# The required-ness of the apply trio keys on the APPLY DECLARATION, not on the
# cutpoint. Keying it on the cutpoint put `적용 주체: 사람` — whose own meaning
# is "the pipeline stops at merge and hands the command to a person" — outside
# its own domain, so the handover the grammar exists to express became
# inexpressible. The two axes answer different questions: the cutpoint says how
# far the PIPELINE may go, the apply command says whether this slice HAS an
# apply at all.
#
# `slicing_fields_ok <doc> base` leaves out what a single slice owns — the
# reason fields of a new-grammar block, the `라벨 인정` defects and the
# merge-order defects — so the
# driver can tell a declaration it cannot read from one with a defective slice
# it can park on its own.
slicing_fields_ok() {
  local doc="$1" mode="${2:-}" id v f
  for id in $(slice_ids "$doc"); do
    for f in 스킬 레포 '선언 파일' 선행 절단점; do
      [ -n "$(slice_field "$doc" "$id" "$f")" ] || { warn "슬라이스 $id: 필수 필드 '$f' 없음"; return 1; }
    done
    if [ "$mode" != "base" ]; then
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        [ -n "$(slice_field "$doc" "$id" "$f")" ] || { warn "슬라이스 $id: 필수 필드 '$f' 없음"; return 1; }
      done <<EOF
$(slice_reason_keys "$doc" "$id")
EOF
    fi
    cutpoint_index "$(slice_field "$doc" "$id" '절단점')" >/dev/null \
      || { warn "슬라이스 $id: 절단점 토큰이 어휘에 없음"; return 1; }
    # `리뷰 정책` is OPTIONAL and defaults to `선리뷰후머지`. The cutpoint says
    # how far a slice may go and cannot say when review happens, which is a
    # different axis entirely — a slice may be authorized to merge and still owe
    # its review afterwards.
    # THIS WHOLE FUNCTION IS A DECLARATION CHECK, NOT THE GATE'S ACCEPTANCE —
    # the router's slicing branch and the driver's planner both call it, and a
    # failure here refuses the whole segment plan, so a value a design skill
    # tells its author to write must pass it. A green answer proves the
    # declaration is readable and proves nothing about what the gate admits.
    #
    # The vocabulary goes through `review_policy_index` rather than through a
    # second literal list. A copy here would be the drift surface the single
    # enumeration exists to remove.
    v=$(slice_field "$doc" "$id" '리뷰 정책')
    if [ -n "$v" ]; then
      review_policy_index "$v" >/dev/null \
        || { warn "슬라이스 $id: 리뷰 정책 토큰이 어휘에 없음: '$v'"; return 1; }
      # THE CEILING REPLACES THE PRE-AUTHORIZATION GUARD that used to stand here.
      # That guard asked whether the manifest carried ANY `사전 인가` row — not one
      # about this slice, not one about review — so any authorization for anything
      # let `리뷰없음` through, and a manifest with none refused it however it was
      # declared. It was decoration, and the real predicate is the target's own
      # ceiling: a slice may declare no looser than the target it runs against.
      # `선머지후리뷰` does not remove the review, it defers it — the gate leaves a
      # `리뷰 의무` row and the run cannot terminate while one is `미이행`.
      local sl_al sl_ceil
      # Backticks stripped, the same way `plan_repo` strips them: the declaration
      # writes the slug as inline code, and an unstripped value matches no target
      # so the lookup falls back to the home alias and compares against the wrong
      # ceiling — silently, and in the loosening direction.
      sl_al=$(alias_for_slug "$(slice_field "$doc" "$id" '레포' | tr -d '`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" 2>/dev/null) || sl_al=""
      [ -n "$sl_al" ] || sl_al=$(home_alias)
      sl_ceil=$(target_field "$sl_al" '리뷰 정책 상한')
      [ -n "$sl_ceil" ] || sl_ceil='선리뷰후머지'
      if review_policy_index "$sl_ceil" >/dev/null 2>&1 \
         && [ "$(review_policy_index "$v")" -gt "$(review_policy_index "$sl_ceil")" ]; then
        warn "슬라이스 $id: 리뷰 정책 '$v' 이 대상 '$sl_al' 의 상한 '$sl_ceil' 을 넘습니다"
        return 1
      fi
    fi
    # `화면` is OPTIONAL: `없음`, or screen ids `[a-z0-9-]+` joined by `, `. Only
    # the shape is checked here — whether an id names a screen of the sidecar is
    # the dispatch site's question. The rule sits outside the `base` guard
    # because the gate's slicing check calls this function in `base` mode and
    # carries its first defect line; inside the guard the gate would never see
    # a malformed value, and the two checkers would read two grammars.
    v=$(slice_field "$doc" "$id" '화면')
    if [ -n "$v" ] && [ "$v" != "없음" ]; then
      printf '%s\n' "$v" | awk '{
          n = split($0, part, /, /)
          for (i = 1; i <= n; i++) if (part[i] !~ /^[a-z0-9-]+$/) exit 1
        }' \
        || { warn "슬라이스 $id: 화면이 '없음' 이나 쉼표 + 공백으로 나눈 [a-z0-9-]+ 화면 id 목록이 아님: '$v'"; return 1; }
    fi
    # `잔여 항목` is OPTIONAL, and `없음` says the slice owns no item. Otherwise
    # every element it names has to be a verbatim heading of the residual
    # section in 「」: an element of another shape, or one naming a heading the
    # section does not carry, is a share no item can match, so the check that
    # reads it would silently see nothing.
    v=$(slice_field "$doc" "$id" '잔여 항목')
    if [ -n "$v" ] && [ "$v" != "없음" ]; then
      case "$v" in 「*」) : ;; *) warn "슬라이스 $id: 잔여 항목이 「」 로 감싼 표제 목록이나 '없음' 이 아님"; return 1 ;; esac
      local rh rhs
      rhs=$(defenced "$doc" | awk '/^## /{inr = ($0 == "## 구현 시 검증 항목"); next} inr && /^### /{sub(/[ \t\r]+$/, ""); print}')
      while IFS= read -r rh; do
        [ -n "$rh" ] || continue
        case "$rh" in '### R'[0-9]*'. '*) : ;; *) warn "슬라이스 $id: 잔여 항목에 \`### R<n>. \` 표제가 아닌 원소가 있음: $rh"; return 1 ;; esac
        case "
$rhs
" in
          *"
$rh
"*) : ;;
          *) warn "슬라이스 $id: 잔여 항목의 표제가 '## 구현 시 검증 항목' 에 없음: $rh"; return 1 ;;
        esac
      done <<EOF
$(slice_residual_headings "$doc" "$id")
EOF
    fi
    v=$(slice_field "$doc" "$id" '적용 명령')
    if [ -n "$v" ]; then
      [ -n "$(slice_field "$doc" "$id" '적용 주체')" ] || { warn "슬라이스 $id: 적용 명령이 있는데 적용 주체가 없음"; return 1; }
      [ "$(slice_field "$doc" "$id" '적용 주체')" != "파이프라인" ] \
        || [ -n "$(slice_field "$doc" "$id" '폭발 반경')" ] \
        || { warn "슬라이스 $id: 적용 주체가 파이프라인인데 폭발 반경이 없음"; return 1; }
    fi
    # NO `SKILL.md` ⇒ `README.md` RULE HERE. README is generated from skill
    # frontmatter, so whether a slice changes it depends on whether the slice
    # creates a skill or edits frontmatter — a body-only edit leaves README as
    # it was. The declaration cannot show which, so the designer judges it, and
    # a substring rule refused every body-only slice whose designer judged
    # correctly; no audit or reconverge stage could repair a declaration that
    # was right. A slice that does regenerate README without declaring it is
    # still caught: `fileset_escape` parks it as an edit outside its files.
  done
  if [ "$mode" != "base" ]; then
    v=$(slicing_label_ack_defects "$doc" | sed -n 1p)
    [ -z "$v" ] || { warn "$v"; return 1; }
    v=$(slicing_order_defects "$doc" | sed -n 1p)
    [ -z "$v" ] || { warn "$v"; return 1; }
  fi
  return 0
}

# The three branches.
#   미통치   — no declaration. Today's path: dispatch the planner, no gate.
#   선언통치 — declaration complete. The shell builds the plan and the planner
#              is NOT dispatched, so there is no judgement to gate.
#   선언불완전 — a real author-grouping signal that is mechanically incomplete.
#              Dispatch the planner and park on a false adoption flag.
slicing_branch() {
  local doc="$1" rc
  slicing_present "$doc"; rc=$?
  case "$rc" in
    3) die "선언 파스: 닫히지 않은 펜스 — 이후 전부가 「안」으로 읽혀 선언이 조용히 강등된다" ;;
    2) die "선언 파스: 펜스 밖 「## 구현 슬라이싱」 매치가 둘 이상 — 모호한 문서를 조용히 하나로 고르지 않는다" ;;
    1) printf '미통치'; return 0 ;;
  esac
  # A DEFECT ONE SLICE OWNS DOES NOT SEND THE WHOLE DOCUMENT TO THE PLANNER. The
  # planner path writes every dependency as `선행` and drops the merge-order
  # kind, so a single slice's missing reason would have rewritten every other
  # slice's plan. The declaration is planned as written and `plan_from_declaration`
  # parks the owner and what reaches it.
  if slicing_fields_ok "$doc"; then printf '선언통치'
  elif slicing_fields_ok "$doc" base 2>/dev/null; then printf '선언통치'
  else printf '선언불완전'; fi
}

# ---------------------------------------------------------------------------
# Grant. The driver is READ-ONLY here, by construction and not by discipline:
# an all-night process with no write path to its own authorization cannot widen
# it however it fails.
# ---------------------------------------------------------------------------
grant_field() {
  # $1 = run-id block, $2 = field name. Reads the CANON rendering.
  awk -v want="## 인가 $1" -v key="$2" '
    $0 == want { inblock=1; next }
    inblock && /^## / { exit }
    inblock {
      pat = "^\\*\\*" key "\\*\\*: "
      if ($0 ~ pat) { sub(pat, "", $0); print; exit }
    }
  ' "$GRANT"
}

grant_blocks() { grep -E '^## 인가 ' "$GRANT" 2>/dev/null | sed -E 's/^## 인가 //' || true; }

grant_owner_doc() {
  # The grant's ownership field, read the SAME way by both readers. The trailing
  # whitespace strip was on one side only, so a grant written with a space before
  # the `;` matched in one process and not in the other.
  sed -n '2p' "$GRANT" | sed -n 's/.*owner-doc=\([^;]*\).*/\1/p' | sed 's/[[:space:]]*$//'
}

grant_owner_doc_into() {
  # grant_owner_doc_into <out-var> — `grant_owner_doc` without its newline,
  # assigned to <out-var>: the second line read with `read`, the value after
  # its last `owner-doc=` up to the next `;`, trailing whitespace cut. A line
  # holding a byte outside ASCII, or a grant that is not a file, goes through
  # the `sed` form, whose `.` does not match an invalid byte.
  #
  # The gate's run directory cache answers when it holds this grant's bytes
  # (`precache_grant_check`, run by the gate before this), and is handed the
  # value this call reads otherwise.
  local __godc_v=''
  if [ "${PRECACHE_G_HIT:-0}" = 1 ] && [ "$PRECACHE_GC_PATH" = "$GRANT" ]; then
    printf -v "$1" '%s' "$PRECACHE_GC_OWNER"; return 0
  fi
  grant_owner_doc_read_into __godc_v
  if [ -n "${PRECACHE_GN_PATH:-}" ] && [ "$PRECACHE_GN_PATH" = "$GRANT" ]; then
    PRECACHE_GN_OWNER=$__godc_v; PRECACHE_GN_HAVE_OWNER=1
  fi
  printf -v "$1" '%s' "$__godc_v"
}

grant_owner_doc_read_into() {
  # grant_owner_doc_read_into <out-var> — `grant_owner_doc_into` read from the
  # grant file itself.
  local __god_l='' __god_v=''
  if [ ! -f "$GRANT" ]; then printf -v "$1" '%s' "$(grant_owner_doc)"; return 0; fi
  { IFS= read -r __god_l; __god_l=''; IFS= read -r __god_l; } < "$GRANT"
  case "$__god_l" in
    *[![:ascii:]]*) printf -v "$1" '%s' "$(grant_owner_doc)"; return 0 ;;
    *owner-doc=*)
      __god_v="${__god_l##*owner-doc=}"; __god_v="${__god_v%%;*}"
      __god_v="${__god_v%"${__god_v##*[![:space:]]}"}" ;;
  esac
  printf -v "$1" '%s' "$__god_v"
}

owner_doc_match() {
  # owner_doc_match <매니페스트 헤더 값> <인가 기록 값>
  #
  # THE ACCEPTANCE SET LIVES IN ONE PLACE because it has two readers — the
  # driver's kickoff check and the gate's per-act check — and a run whose grant
  # satisfies one but not the other starts and then has every act refused. That
  # failure is silent all the way down: the stage exits clean with no artifact,
  # which is classified as a hollow success, retried once and parked, so what
  # reaches the morning is "no artifact" and never "the grant did not match".
  #
  # TWO SPELLINGS ARE CORRECT FOR A RUN WITH NO DOCUMENT. The kickoff template
  # instructs `owner-doc=<document key> | (없음)`, so a writer following it
  # literally puts `(없음)`; the driver folds an absent document onto the anchor
  # key. Both name the same run and the writing side cannot see which the reader
  # wanted. The fold is conditioned on the MANIFEST HEADER carrying the absence
  # marker — and the preflight now checks that header against the body — so a run
  # that really does name a document folds nothing and a mismatched key is still
  # a hard stop.
  local m="$1" g="$2" ak
  [ -n "$g" ] || return 1
  if [ "$m" = "$g" ]; then return 0; fi
  if [ "$m" = "(없음)" ]; then
    if [ -n "${MANIFEST:-}" ]; then ak=$(manifest_field '런 정체' '앵커 키'); else ak="${ANCHOR_KEY:-}"; fi
    if [ -n "$ak" ] && [ "$g" = "$ak" ]; then return 0; fi
  fi
  return 1
}

check_grant() {
  [ -f "$GRANT" ] || die "인가 기록이 없습니다: $GRANT (킥오프 스킬이 먼저 돌아야 합니다)"

  # Provenance guard (sidecar.md §1.2). Absence of owner-doc= is a mismatch.
  # Compared against the MANIFEST HEADER and not against `$DOC_KEY`, because the
  # gate compares against the header and the two must receive the same set. They
  # did not: this reader took `$DOC_KEY` — the anchor key on a documentless run —
  # while the gate took the header, so a grant written with the anchor-key
  # spelling passed here and was then refused by EVERY gate call the run made.
  # The stage does nothing, exits clean, is classified a hollow success, retried
  # once and parked; the night empties out and the ledger never names the cause.
  local owner mowner
  owner=$(grant_owner_doc)
  [ -n "$owner" ] || die "인가 기록에 owner-doc= 이 없습니다 — fail-closed"
  # The degenerate `--doc` entry has no manifest at all, so the document key is
  # the only authority there.
  if [ -n "${MANIFEST:-}" ]; then mowner=$(manifest_hdr_field 'owner-doc'); else mowner="$DOC_KEY"; fi
  owner_doc_match "$mowner" "$owner" \
    || die "인가 기록의 owner-doc= 이 매니페스트와 다릅니다: '$owner' vs '$mowner'"

  # Foreign grant. §1.4 forbids deletion and {slug} folds every run of one
  # document onto one path, so run N+1 finds a grant it did not write. Silently
  # inheriting a previous run's merge permission is the one failure here that is
  # both invisible and irreversible.
  local found=0 b
  while IFS= read -r b; do
    [ -n "$b" ] || continue
    if [ "$b" = "$RUN_ID" ]; then found=1; else
      warn "외래 인가 블록 발견: $b"
      FOREIGN_GRANTS="${FOREIGN_GRANTS:-}$b "
    fi
  done <<EOF
$(grant_blocks)
EOF
  if [ -n "${FOREIGN_GRANTS:-}" ]; then
    notify_send "외래 인가 발견 — 런 정지" "이 문서의 인가 기록에 이 런의 것이 아닌 블록이 있습니다: ${FOREIGN_GRANTS}"
    die "외래 인가 — 하드 스톱. 사람이 확인해야 계속됩니다."
  fi
  [ "$found" = "1" ] || die "이 런($RUN_ID)의 인가 블록이 없습니다"
}

# The ordered permission cutpoint. Index comparison decides autonomy.
readonly CUTPOINTS="커밋 브랜치 push PR 머지 배포 머지후착수"

# Display form vs stored token. These are NOT the same string and the difference
# is load-bearing: the human-facing ladder reads `머지 후 후속 착수` with spaces
# while the stored token is `머지후착수`. A grant written from the display form
# therefore matched nothing, `cutpoint_index` answered 0, and `authorized()`
# silently denied EVERY act — the most permissive grant authorized nothing.
# The mapping is explicit so the two forms can never drift apart again.
cutpoint_display() {
  case "$1" in
    커밋)       printf '커밋' ;;
    브랜치)     printf '브랜치' ;;
    push)       printf 'push' ;;
    PR)         printf 'PR' ;;
    머지)       printf '머지' ;;
    배포)       printf '배포' ;;
    머지후착수) printf '머지 후 후속 착수' ;;
    *)          return 1 ;;
  esac
}

# Accepts either form and returns the stored token; non-zero on anything else.
cutpoint_token() {
  local tok
  cutpoint_token_into tok "$1" || return 1
  printf '%s' "$tok"
}

# cutpoint_token_into <out-var> <want> — `cutpoint_token`, assigned to
# <out-var>. A stored token is matched first, without a subshell; only a value
# that is no stored token is compared with each token's `cutpoint_display`
# form, in the order of CUTPOINTS.
cutpoint_token_into() {
  local __ctk_c
  for __ctk_c in $CUTPOINTS; do
    [ "$__ctk_c" = "$2" ] && { printf -v "$1" '%s' "$__ctk_c"; return 0; }
  done
  for __ctk_c in $CUTPOINTS; do
    [ "$(cutpoint_display "$__ctk_c")" = "$2" ] && { printf -v "$1" '%s' "$__ctk_c"; return 0; }
  done
  return 1
}

# `0` is no longer a sentinel for "unknown" — an unrecognized cutpoint is a HARD
# ERROR, not a silent denial. A typo in a grant used to cost the whole night's
# output while reporting nothing; now it stops at the point of the typo.
#
# The error is signalled by the RETURN STATUS, not by calling `die` here. This
# function is always invoked inside `$( )`, and `exit` from a command
# substitution kills only that subshell — the caller would carry on with an
# empty string and fall straight back into the silent denial this replaces.
# Callers turn the non-zero status into the hard stop.
cutpoint_index() {
  local i
  cutpoint_index_into i "$1" || return 1
  printf '%s' "$i"
}

# cutpoint_index_into <out-var> <want> — `cutpoint_index`, assigned to
# <out-var>; the same warning and the same non-zero status on an unknown token.
cutpoint_index_into() {
  local __cpi_tok __cpi_i=0 __cpi_c
  cutpoint_token_into __cpi_tok "$2" || {
    warn "미인식 절단점 토큰: '${2}' — 허용 토큰: ${CUTPOINTS}"
    return 1
  }
  for __cpi_c in $CUTPOINTS; do
    __cpi_i=$((__cpi_i + 1))
    [ "$__cpi_c" = "$__cpi_tok" ] && { printf -v "$1" '%s' "$__cpi_i"; return 0; }
  done
  return 1
}
authorized() {
  # authorized <act> — true when the act is at or below the granted cutpoint.
  # Both lookups hard-stop on an unrecognized token rather than returning 0, so
  # this comparison never runs on a silently-denied value. `die` sits HERE, in
  # the parent shell, because that is the only place it can actually stop the
  # run — see the note on `cutpoint_index`.
  local act_i grant_i granted
  act_i=$(cutpoint_index "$1") || die "인가 판정 불가 — 행위 토큰 '$1'이 절단점 어휘에 없다"
  granted=$(grant_field "$RUN_ID" '권한 절단점')
  grant_i=$(cutpoint_index "$granted") \
    || die "인가 판정 불가 — 인가 기록의 절단점 '${granted}'이 어휘에 없다 (표시 문면과 저장 토큰을 확인할 것)"
  [ "$act_i" -le "$grant_i" ]
}

# The ordered review policy, strict → loose. The order is load-bearing: a
# ceiling is "at or below", so the comparison only means anything if the axis
# runs one way. Reading the axis backwards and picking the far end is the human
# version of the defect this axis exists to close, and it is the one error a
# runtime check cannot catch — hence the assertion in the lint target.
#
# THIS LITERAL IS THE ONLY ENUMERATION OF THE VOCABULARY IN THE TREE. The rule
# checkers are separate `/bin/sh` processes and receive resolved integers rather
# than tokens, so there is no second copy to drift out of step with this one. A
# typo surfaces as a runtime hard failure on the first call, exactly the way an
# unrecognized cutpoint does. That is why this axis gets no lint script of its
# own: there is nothing for one to compare.
readonly REVIEW_POLICIES="선리뷰후머지 선머지후리뷰 리뷰없음"

# 0-based index, non-zero exit on anything outside the vocabulary. There is no
# display form to map — unlike the cutpoint ladder, the stored token is the only
# spelling this axis has, so no `review_policy_display` exists to drift from it.
#
# Same signalling discipline as `cutpoint_index`: the error is the RETURN
# STATUS and never a `die` here, because this runs inside `$( )` where `exit`
# kills only the subshell and leaves the caller carrying on with an empty
# string — which is the silent denial the status exists to prevent.
review_policy_index() {
  local want="$1" i=0 p
  for p in $REVIEW_POLICIES; do
    [ "$p" = "$want" ] && { printf '%s' "$i"; return 0; }
    i=$((i + 1))
  done
  warn "미인식 리뷰 정책 토큰: '${want}' — 허용 토큰: ${REVIEW_POLICIES}"
  return 1
}

# ---------------------------------------------------------------------------
# Ledger. Single writer, main worktree, append-only.
# ---------------------------------------------------------------------------
ledger_scope_resolve() {
  # ledger_scope_resolve — decide how this run's rows are found, and do it while
  # the answer is still visible.
  #
  # THE HEADING IS NOT A LEDGER-WIDE CONVENTION, and reading as if it were is how
  # the guard below came to pass on the very state it was built to refuse.
  # `ledger_init` is the only writer that emits `## 실행 <run-id>`; the gate is
  # the ledger's OTHER writer and emits no headings at all. Measured on this
  # repository's own `docs/pipeline-run/`: of the 68 ledgers carrying a
  # `- \`segment\`` row, 65 carry no `## 실행 ` line anywhere — and one of the 65
  # is the ledger of a run that had a segment planned, a branch, and an open pull
  # request. Point a second invocation at such a file and `ledger_init` appends
  # the heading at the END, every existing row stays above it, and a block-scoped
  # read answers "no segments" for a run that plainly has one.
  #
  #   블록 — the ledger already carries `## 실행 ` lines, so the heading
  #          discipline is in force in this file and rows are attributable by
  #          block. An empty block then genuinely means a new run, which is what
  #          lets the second run of a document proceed.
  #   파일 — no `## 실행 ` line anywhere AND the ledger is named for this run
  #          (`<run-id>.md`, the manifest path). One file is one run by
  #          construction of the name, so every row in it is this run's and no
  #          anchor is needed to say so.
  #   불명 — no `## 실행 ` line anywhere, the file is NOT named for this run, and
  #          it carries `segment` rows. Those rows cannot be attributed to a run
  #          at all, and "I found no rows" is the one answer that must not be
  #          given for them.
  if [ -f "$LEDGER" ] && grep -qE '^## 실행 ' "$LEDGER" 2>/dev/null; then
    LEDGER_SCOPE=블록
  elif [ "${LEDGER##*/}" = "$RUN_ID.md" ]; then
    LEDGER_SCOPE=파일
  elif [ -f "$LEDGER" ] && grep -qF -- '- `segment`' "$LEDGER" 2>/dev/null; then
    LEDGER_SCOPE=불명
  else
    LEDGER_SCOPE=블록
  fi
}

ledger_init() {
  mkdir -p "$(dirname "$LEDGER")"
  if [ ! -f "$LEDGER" ]; then
    {
      printf '# 파이프라인 런 원장 — %s\n' "$SLUG"
      printf '<!-- cc-pipeline-run v1; writer=orchestrator; reader=orchestrator; owner-doc=%s; origin-worktree=%s; NOT a design doc; mechanism-local, never staged by a skill -->\n' \
        "$DOC_KEY" "$(cd "$DOC_DIR" && git rev-parse --show-toplevel 2>/dev/null || printf '%s' "$DOC_DIR")"
      printf '\n## 계획 %s\n' "$RUN_ID"
    } > "$LEDGER"
  fi
  # AN ANCHORLESS LEDGER STAYS ANCHORLESS. Appending the heading here would make
  # the file look block-disciplined to the NEXT invocation (`--replan`, or any
  # call naming the same file), which would then scope to a block holding none of
  # the rows written before the append — the same silent zero, one call later.
  # `불명` is included for the same reason and one more: the run is about to be
  # refused, and a refused run leaves the ledger as it found it.
  case "$LEDGER_SCOPE" in 파일|불명) return 0 ;; esac
  grep -qE "^## 실행 $RUN_ID$" "$LEDGER" || printf '\n## 실행 %s\n' "$RUN_ID" >> "$LEDGER"
}

# The driver's row cap, and it is deliberately the gate's number. Both writers
# append to ONE ledger that one set of readers parses, so a value that fits
# through one door and not the other is a row the morning can only half read.
readonly RUN_ROW_MAX=1024

# The per-field budget for a value with no bound of its own. Small enough that a
# row carrying one of them still has room for its digest, its worktree path and
# the sidecar pointer appended after the clip.
readonly RUN_FIELD_MAX=300

run_clip() {
  # run_clip <text> <max-bytes> — clipped values SAY they were clipped.
  #
  # A COPY OF `gate_clip`, AND THE COPY CARRIES AN OBLIGATION. The two writers
  # append to one ledger that one set of readers parses, exactly as the field
  # normalization below does, so a change made on one side and not the other
  # splits them silently. Measured and cut in BYTES: `wc -c` counts bytes while
  # `cut -c` counts characters here, so a character-wise cut returns up to three
  # times the budget over Korean text, and a byte-wise one lands inside a UTF-8
  # sequence. The trailing partial sequence is dropped by reading the last lead
  # byte's announced length.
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

run_row_safe() {
  # run_row_safe <text> <max-bytes> — one row-safe field value, bounded.
  # The counterpart of `gate_row_safe`, and marked on both sides for the same
  # reason `run_clip` is.
  run_clip "$(printf '%s' "$1" | tr '|' '/' | tr '\n\r' '  ' | tr -s ' ')" "$2"
}

declared_field_for_row() {
  # declared_field_for_row <세그먼트 id> <값> [사이드카 접두사] — the row value for
  # a field that has no bound of its own, with the whole of it kept beside the run.
  #
  # THE PREFIX IS WHAT LETS ONE ROW CARRY MORE THAN ONE UNBOUNDED FIELD. The name
  # was fixed at `declared`, so the only field that could use this was the
  # declared set — and the escape row three fields over carries the ACTUAL edited
  # set and the escape list, both of which grow with the same declaration that
  # makes the declared set long. Defaulting the prefix leaves both existing call
  # sites byte-identical.
  #
  # THE CALLER IS THE ONLY PARTY THAT CAN DO THIS. `ledger_row`'s cap is a `die`,
  # and its message tells the reader to move long values out — which nobody
  # downstream can do, because by the time the writer is looking at the row the
  # row is already assembled and the caller is gone. A kickoff that declares
  # twenty paths is an ordinary declaration, and Korean paths run three bytes to
  # the character, so the cap is reachable at kickoff — where hitting it ends the
  # whole unattended run at its first row. The gate answered the same problem the
  # same way for its dependency cone, so this is that shape rather than a new
  # one.
  local id="$1" v="$2" pfx="${3:-declared}" n side
  n=$(printf '%s' "$v" | wc -c | tr -d ' ')
  if [ "${n:-0}" -le "$RUN_FIELD_MAX" ]; then printf '%s' "$v"; return 0; fi
  side="${RUN_DIR:-}/$pfx.$id"
  if [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR" ]; then
    printf '%s\n' "$v" > "$side" 2>/dev/null || true
  fi
  # A SIDECAR FAILURE MUST NOT END THE RUN — that is the very shape being removed
  # here — so the clip stands on its own and the path is named only once the file
  # is actually there.
  if [ -f "$side" ]; then
    printf '%s (전체: %s)' "$(run_row_safe "$v" "$RUN_FIELD_MAX")" "$side"
  else
    run_row_safe "$v" "$RUN_FIELD_MAX"
  fi
}

decl_norm() {
  # decl_norm <value> — one declaration value in the form compared across runs:
  # row-safe as every writer leaves it, with backticks and the outer whitespace
  # gone, so a value read off a row and the same value read off the document
  # compare equal.
  printf '%s' "$1" | tr '|' '/' | tr '\n\r' '  ' | tr -s ' ' | tr -d '`' \
    | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

slice_decl_digest() {
  # slice_decl_digest <doc> <slice id> — sha256 of the slice's WHOLE declaration:
  # `선언 파일`, `레포`, `선행`, `절단점` and `리뷰 정책`, each through
  # `decl_norm`, one `키=값` line apiece in that order, an undeclared field as
  # an empty value.
  #
  # THE PLANNED ROW CARRIES THIS BESIDE THE FIELDS because the fields are
  # bounded and the declaration is not: `declared_field_for_row` keeps only the
  # first ~289 bytes of a long `선언 파일`, so a later run comparing that clip
  # with the document saw a list grown at its END as unchanged. The digest is
  # whole whatever the length and needs no sidecar to have survived.
  #
  # `머지 순서` IS A SIXTH LINE ONLY WHEN IT IS NOT `없음`. A block without the
  # line and a block reading `**머지 순서**: 없음` hash to what the five-line
  # function gave the same block, so a frozen document's planned rows still
  # match a later run's import, and only a slice that declares a merge-order
  # predecessor moves its digest. `라벨 인정` follows the same rule: a line
  # only when the field is present and not `없음`.
  local doc="$1" id="$2" k dk mo la
  mo=$(slice_field "$doc" "$id" '머지 순서' 2>/dev/null || true)
  la=$(slice_field "$doc" "$id" '라벨 인정' 2>/dev/null || true)
  {
    for k in '선언 파일 집합' '레포' '선행' '절단점' '리뷰 정책'; do
      dk=$k
      [ "$k" = '선언 파일 집합' ] && dk='선언 파일'
      printf '%s=%s\n' "$k" "$(decl_norm "$(slice_field "$doc" "$id" "$dk" 2>/dev/null || true)")"
    done
    [ -z "$(dep_tokens "$mo")" ] || printf '%s=%s\n' '머지 순서' "$(decl_norm "$mo")"
    [ -z "$la" ] || [ "$la" = "없음" ] || printf '%s=%s\n' '라벨 인정' "$(decl_norm "$la")"
  } | shasum -a 256 | cut -d' ' -f1
}

# --- the chained row frame, shared by both writers ---------------------------
#
# The gate's writer stamps every row with `교대=<n>` and ends it with
# `prev=<sha256>` of the previous row, read inside the ledger lock. This
# writer does neither for the series it has always written, and those rows stay
# exactly as they were. For `stage-lease` and `stage-wait` both writers must put
# the SAME bytes on the SAME chain, and two copies of a frame agree only for as
# long as nobody edits one of them — so the frame lives here once and the gate's
# old names are one-line wrappers over it (the gate sources this file).
#
# NOTHING BELOW MAY NAME A `GATE_*` CONSTANT OR A `gate_*` FUNCTION. The driver
# runs under `set -euo pipefail` without the gate loaded, where the first is an
# unbound variable and the second is command not found — on the path that
# writes a row, which is where a death is least visible.
#
# A CALL TO A `gate_*` FUNCTION MADE ONLY INSIDE THE BRANCH WHERE
# `declare -F <name>` SUCCEEDED IS THE ONE EXCEPTION. That guard is what rules
# out the command-not-found death above, so the reason for the ban does not
# reach it. Today the exception is `rundir_ledger` and `rundir_row` and
# nothing else. There is no exception for a `GATE_*` constant.

run_shift_number() {
  # The number of the shift that HOLDS THE ROUTING SEAT as this row is written.
  # A shift reads its own marker — `CC_PIPELINE_SHIFT_ID` is `<run-id>#<n>` and
  # the launcher wrote that `<n>` — and the absence of the marker is the lead's
  # seat, `0`, never a count of launches. `gate_shift_number` records why each
  # of those two halves replaced an earlier expression.
  local n
  run_shift_number_into n
  printf '%s' "$n"
}

run_shift_number_into() {
  # run_shift_number_into <out-var> — `run_shift_number`, assigned instead of
  # printed.
  local __rsn=''
  # `__rsn` is the only local, so a caller's <out-var> named anything else is
  # assigned in the caller's scope.
  if [ -n "${CC_PIPELINE_SHIFT_ID:-}" ]; then
    __rsn="${CC_PIPELINE_SHIFT_ID##*#}"
    case "$__rsn" in ''|*[!0-9]*) __rsn='' ;; esac
  fi
  printf -v "$1" '%s' "${__rsn:-0}"
}

run_row_body() {
  # run_row_body <계열> <field=value> ... — the row text minus the
  # ` | prev=<sha256>` tail: separators mapped out of every key and value, the
  # shift number added unless the caller supplied one. THE ONE DEFINITION OF THE
  # ROW GRAMMAR for every chained row, whichever writer appends it.
  #
  # `%%=*` cuts the key at the first `=`, so reassembling cannot change how many
  # fields the row has. Rotated through the positional parameters rather than an
  # array: the interpreter floor is bash 3.2 and the argument list is the one
  # ordered container available without one.
  #
  # The separator mapping is parameter expansion, so assembling a row starts no
  # process: `|` becomes `/`, and each newline and carriage return a space.
  local body
  run_row_body_into body "$@"
  printf '%s' "$body"
}

run_row_body_into() {
  # run_row_body_into <out-var> <계열> <field=value> ... — `run_row_body`'s row
  # text, assigned to <out-var> instead of printed, so a caller reads it
  # without a command substitution. Its locals carry a `__rrb_` prefix so no
  # caller's <out-var> is one of them.
  local __rrb_out="$1"; shift
  local __rrb_series="$1"; shift
  local __rrb_body __rrb_f __rrb_k __rrb_v __rrb_shift=0 __rrb_sn
  local __rrb_n=$# __rrb_i=0
  while [ "$__rrb_i" -lt "$__rrb_n" ]; do
    __rrb_f="$1"; shift; __rrb_i=$((__rrb_i + 1))
    case "$__rrb_f" in
      *=*) __rrb_k="${__rrb_f%%=*}"; __rrb_v="${__rrb_f#*=}"
           __rrb_k="${__rrb_k//|//}"; __rrb_k="${__rrb_k//$'\n'/ }"; __rrb_k="${__rrb_k//$'\r'/ }"
           __rrb_v="${__rrb_v//|//}"; __rrb_v="${__rrb_v//$'\n'/ }"; __rrb_v="${__rrb_v//$'\r'/ }"
           __rrb_f="$__rrb_k=$__rrb_v" ;;
    esac
    set -- "$@" "$__rrb_f"
  done
  for __rrb_f in "$@"; do case "$__rrb_f" in 교대=*) __rrb_shift=1 ;; esac; done
  __rrb_body="- \`$__rrb_series\`"
  if [ "$__rrb_shift" != "1" ]; then
    run_shift_number_into __rrb_sn
    __rrb_body="$__rrb_body | 교대=$__rrb_sn"
  fi
  for __rrb_f in "$@"; do __rrb_body="$__rrb_body | $__rrb_f"; done
  printf -v "$__rrb_out" '%s' "$__rrb_body"
}

run_row_bytes_of_body() {
  # run_row_bytes_of_body <body> — the bytes the row will occupy: the body, a
  # 64-character stand-in for `prev` (a sha256 in every case, so its width is
  # known before its value is) and the newline. BYTES, BY `wc -c`: the rows are
  # Korean, and a character count reads three to four times under the byte
  # count the cap is about. It knows no cap; each caller compares against its own.
  local n
  run_row_bytes_of_body_into n "$1"
  printf '%s\n' "$n"
}

run_row_bytes_of_body_into() {
  # run_row_bytes_of_body_into <out-var> <body> — `run_row_bytes_of_body`,
  # assigned instead of printed. The length is taken under the C locale, where
  # `${#…}` counts bytes, so it is the same number `wc -c` gives: the body, the
  # ` | prev=` text, 64 digest characters and the newline.
  local LC_ALL=C
  local __rrbb="$2"
  printf -v "$1" '%s' "$(( ${#__rrbb} + 8 + 64 + 1 ))"
}

run_chain_tip() {
  # The digest of the ledger's last ROW, or of the run block heading when no row
  # has been written yet. Rows and not lines: the ledger is also the morning
  # report, so prose lands in it between rows, and hashing the last LINE made an
  # untouched ledger read as broken at row 1.
  #
  # The character-type axis is pinned for the verifier's sake — this is the
  # value `gate_chain_verify`'s walk is compared against, and a locale that
  # changed one side and not the other would manufacture breaks. The locked
  # script in `run_chained_append` does NOT pin it, and that difference is
  # carried as it was found rather than repaired: repairing it changes the tip
  # an existing ledger computes.
  #
  # The last row is cut from the `grep` output by expansion — every row starts
  # with `` - ` `` and is never empty, so it is the text after the last newline —
  # and the digest from the `shasum` line the same way.
  local last __rct_h
  local LC_CTYPE=C; export LC_CTYPE
  last=$(grep '^- `' "$LEDGER" 2>/dev/null) || true
  last="${last##*$'\n'}"
  [ -n "$last" ] || last="## 실행 $RUN_ID"
  __rct_h=$(printf '%s' "$last" | shasum -a 256)
  printf '%s\n' "${__rct_h%% *}"
}

RUN_LEDGER_GEN_SEQ=0
run_ledger_gen_bump() {
  # run_ledger_gen_bump [<salt>] — after a row append, write a new value into
  # `<run dir>/ledger-gen`, the token a gate read zone compares to decide that
  # the rows it holds are still the ledger's. Every chained row writer calls
  # it once its append has returned, whatever the append's status: a token that
  # moves without a row costs a zone one re-read, a row without a moved token
  # would leave the zone answering an older ledger. The value joins the
  # process id, the shell's clock, a random number, a per-process counter and
  # the caller's salt, and ends in `!`, so a reader that meets a half-written
  # file sees no `!` and does not trust it. Builtins only: no process is
  # started. A run directory that is unset or absent has no zone to tell.
  [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR" ] || return 0
  RUN_LEDGER_GEN_SEQ=$((RUN_LEDGER_GEN_SEQ + 1))
  { printf '%s.%s.%s.%s.%s!\n' "$$" "$SECONDS" "$RANDOM" "$RUN_LEDGER_GEN_SEQ" "${1:-}" \
      > "$RUN_DIR/ledger-gen"; } 2>/dev/null || :
  return 0
}

run_ledger_gen_read_into() {
  # run_ledger_gen_read_into <out-var> — the token `run_ledger_gen_bump` last
  # wrote, read with the builtin `read`. A missing file reads as `none!`, the
  # state before the run's first append. Returns 1 when the file holds no
  # complete token (no trailing `!`): a reader must then treat what it holds as
  # stale.
  local __rlg_v=''
  if [ -e "$RUN_DIR/ledger-gen" ]; then
    { IFS= read -r __rlg_v || :; } 2>/dev/null < "$RUN_DIR/ledger-gen" || __rlg_v=''
  else
    __rlg_v='none!'
  fi
  printf -v "$1" '%s' "$__rlg_v"
  case "$__rlg_v" in *'!') return 0 ;; esac
  return 1
}

run_chained_append() {
  # run_chained_append <body> — append `<body> | prev=<tip>`, the tip read
  # INSIDE the ledger lock. Returns the append's status and never dies: the two
  # writers stop with their own words (`gate_append`'s I/O `die`, this file's
  # `die` in `ledger_row`), so the shared tail must not choose for them.
  #
  # The tip logic is inlined in the locked command because `/bin/sh` cannot see
  # this shell's functions, and the row prefix travels as a positional argument
  # so the backtick in it is parsed by neither shell. This is the gate's
  # unguarded tail; the transition guard stays in `gate_append`, whose fallback
  # needs functions only the gate defines.
  #
  # THE TOOL IS SELECTED BY PLATFORM AND USED ONLY IF IT IS THERE — a suite
  # injecting the host OS reaches this on a runner without the BSD path, and
  # absence falls through to the same sequence without the lock.
  #
  # run_chained_append <body> <prev file> — the same, and the `prev` the row was
  # written with is also put in <prev file>, from inside the same lock. A caller
  # that names the row it just wrote by its `prev` must take the value here:
  # re-reading the ledger's end after the lock is released can find another
  # writer's row.
  local body="$1" pout="${2:-}" tool prev rc=0
  tool=$(lock_tool)
  # A run directory that is named but absent takes the unlocked path too: the
  # lock file cannot be created there, and a row that cannot be locked is still
  # a row the caller must not lose.
  if [ -n "$tool" ] && [ -x "$tool" ] && [ -d "${RUN_DIR:-}" ]; then
    "$tool" -k "$RUN_DIR/ledger.lock" \
      /bin/sh -c '
        last=$(grep "$3" "$2" 2>/dev/null | tail -1)
        [ -n "$last" ] || last="$4"
        prev=$(printf "%s" "$last" | shasum -a 256 | cut -d" " -f1)
        printf "%s | prev=%s\n" "$1" "$prev" >> "$2" || exit $?
        if [ -n "$5" ]; then printf "%s" "$prev" > "$5"; fi
      ' _ "$body" "$LEDGER" '^- `' "## 실행 $RUN_ID" "$pout" || rc=$?
  else
    prev=$(run_chain_tip) || rc=$?
    if [ "$rc" = "0" ]; then
      printf '%s | prev=%s\n' "$body" "$prev" >> "$LEDGER" || rc=$?
    fi
    if [ "$rc" = "0" ] && [ -n "$pout" ]; then
      printf '%s' "$prev" > "$pout" || rc=$?
    fi
  fi
  run_ledger_gen_bump "${#body}"
  return "$rc"
}

# --- stage-lease / stage-wait: the check both writers run --------------------
#
# The patterns sit on lines of their own. `--self-check` strips each line from
# its first `#`, and the identity character set carries one, so a call written
# after a pattern on the same line would vanish from the call-site count.
RUN_LEDGER_ID_RE='^[A-Za-z0-9._:#+-]{1,64}$'
RUN_LEDGER_UUID_RE='^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$'
RUN_LEDGER_LONGHEX_RE='^[0-9A-Fa-f]{16,}$'
RUN_LEDGER_BP_RE='^(0\.[0-9]{4}|1\.0000)/(0\.[0-9]{4}|1\.0000)$'
RUN_LEDGER_ISO_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
RUN_LEDGER_SRC_RE='^[A-Za-z0-9._-]{1,64}$'
RUN_LEDGER_EPOCH_RE='^[0-9][0-9.eE+-]{0,31}$'
RUN_LEDGER_ORG_RE='^org:[0-9a-f]{16}$'
RUN_LEDGER_HOST_RE='^포화 ratio=[0-9]+ ncpu=[0-9]+ 표본=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'

run_ledger_identity_ok() {
  # run_ledger_identity_ok <value> — 0 when the value may stand as an identity on
  # a row: the character set above, at least one alphanumeric, and neither of
  # the two spellings that already MEAN something on a row (`-` is the empty
  # value, `(미상)` the unreadable one). Nothing is trimmed or mapped: two ids
  # that land on one row spelling would bind a lease or a resume to the wrong
  # one, so a value that does not fit is refused as it is.
  local v="${1:-}"
  [[ $v =~ $RUN_LEDGER_ID_RE ]] || return 1
  [[ $v =~ [A-Za-z0-9] ]] || return 1
  case "$v" in -|'(미상)') return 1 ;; esac
  return 0
}

run_ledger_account_ok() {
  # run_ledger_account_ok <value> — an identity that may stand as an ACCOUNT:
  # the inventory id, never an organisation uuid or a hash, so a uuid shape and
  # an all-hex run of sixteen or more are refused on top of the identity rule.
  local v="${1:-}"
  run_ledger_identity_ok "$v" || return 1
  [[ $v =~ $RUN_LEDGER_UUID_RE ]] && return 1
  [[ $v =~ $RUN_LEDGER_LONGHEX_RE ]] && return 1
  return 0
}

run_ledger_lane_ok() {
  # `~`, or a path under `~/` or `/`, not ending in `/`, and free of the row
  # separator, line breaks and `@` — a config directory named after an email
  # must not reach a row, and a `|` mapped to `/` would record a lane that
  # does not exist.
  local v="${1:-}"
  case "$v" in
    '~'|'~/'*|/*) ;;
    *) return 1 ;;
  esac
  case "$v" in
    */|*'|'*|*@*|*"$(printf '\r')"*) return 1 ;;
  esac
  case "$v" in
    *'
'*) return 1 ;;
  esac
  return 0
}

run_ledger_observed_ok() {
  # `none`, `-`, or `<출처>@<epoch>` with exactly one `@`. The source is copied
  # from a usage file without a shape check upstream, so this is where it gets
  # one; refused rather than clipped, because a clipped observation reads as a
  # real one.
  local v="${1:-}" src ep
  case "$v" in none|-) return 0 ;; esac
  case "$v" in *@*@*) return 1 ;; *@*) ;; *) return 1 ;; esac
  src="${v%%@*}"; ep="${v#*@}"
  [[ $src =~ $RUN_LEDGER_SRC_RE ]] || return 1
  [[ $ep =~ $RUN_LEDGER_EPOCH_RE ]] || return 1
  return 0
}

run_ledger_series_check() {
  # run_ledger_series_check <계열> <field=value> ... — 0 when these arguments
  # may become a `stage-lease` or `stage-wait` row, and otherwise LITERALLY 2
  # with one line on stderr naming the refused field and nothing written.
  #
  # IT READS THE ARGUMENTS AS THE CALLER PASSED THEM, before either writer's
  # normalization: after `|` became `/` a check could no longer see that
  # `계정=a|b` was two ids, and the row would carry a third that exists nowhere.
  # The key list is fixed letter for letter and in order, so the two writers'
  # different normalizations (the gate maps keys too, the driver only values)
  # meet only inputs on which both are the identity.
  local series="$1"; shift
  local keys want f k v seat=0 bound=0
  local lease_basis=' first sticky resume-bound resume-migrated reassigned-after-limit reassigned-no-room after-wait shift-seat-fallback single-seat failover-shift '
  local wait_reason=' group-exhausted no-room unknown-concurrency fifo-yield resume-bound-exhausted resume-bound-no-room resume-bound-borrowed pinned-borrowed lease-lock-busy lease-contention lease-hold-busy lease-hold-lost wait-end-refused host-saturated '
  local acct="" basis="" cost="" csrc="" phase="" psrc="" thr="" worst n
  local cost_src='(group-kind|kind|default)'
  case "$series" in
    stage-lease) want='파견 id|계보|계정|레인|예약|비용|비용 출처|근거|관측|단계|단계 출처|문턱' ;;
    stage-wait)  want='계보|그룹|계정|까지|비용|비용 출처|근거|호스트|기록 시각' ;;
    *) printf '%s [run][거부] 원장 계열 검사: 이 검사가 모르는 계열이다 (%s)\n' "$(now_iso)" "$series" >&2; return 2 ;;
  esac
  keys=""
  for f in "$@"; do
    case "$f" in
      *=*) k="${f%%=*}" ;;
      *) printf '%s [run][거부] %s: 「키=값」 모양이 아닌 인자가 있다\n' "$(now_iso)" "$series" >&2; return 2 ;;
    esac
    if [ "$k" = "교대" ]; then
      printf '%s [run][거부] %s: 「교대」 는 기록자가 붙인다 — 호출자가 넘길 수 없다\n' "$(now_iso)" "$series" >&2
      return 2
    fi
    keys="${keys:+$keys|}$k"
  done
  # A WAIT THAT HOLDS A HALT ANSWER'S CARD ends its row with `답 운반`, the
  # answer's ledger line; every other wait row is the fixed list above.
  if [ "$keys" != "$want" ] && ! { [ "$series" = "stage-wait" ] && [ "$keys" = "$want|답 운반" ]; }; then
    printf '%s [run][거부] %s: 키 목록이 「%s」 와 글자 그대로·같은 순서로 같아야 한다\n' "$(now_iso)" "$series" "$want" >&2
    return 2
  fi
  for f in "$@"; do
    k="${f%%=*}"; v="${f#*=}"
    case "$series:$k" in
      'stage-lease:파견 id'|stage-lease:계보|stage-wait:계보)
        run_ledger_identity_ok "$v" || { run_ledger_refuse "$series" "$k" '신원 규칙'; return 2; } ;;
      *:계정)
        acct="$v"
        if [ "$v" != "-" ]; then
          run_ledger_account_ok "$v" || { run_ledger_refuse "$series" "$k" '계정 id 규칙'; return 2; }
        fi ;;
      stage-lease:레인)
        if [ "$v" != "-" ]; then
          run_ledger_lane_ok "$v" || { run_ledger_refuse "$series" "$k" '레인 모양'; return 2; }
        fi ;;
      stage-lease:예약)
        if [ "$v" != "-" ] && ! [[ $v =~ $RUN_LEDGER_BP_RE ]]; then
          run_ledger_refuse "$series" "$k" 'I.FFFF/I.FFFF 모양'; return 2
        fi ;;
      *:비용)
        cost="$v"
        if [ "$v" != "-" ] && ! [[ $v =~ $RUN_LEDGER_BP_RE ]]; then
          run_ledger_refuse "$series" "$k" 'I.FFFF/I.FFFF 모양'; return 2
        fi ;;
      *':비용 출처')
        csrc="$v"
        if [ "$v" != "-" ] && ! [[ $v =~ ^${cost_src}/${cost_src}$ ]]; then
          run_ledger_refuse "$series" "$k" '닫힌 어휘 두 개의 「창5/창7」'; return 2
        fi ;;
      stage-lease:근거)
        basis="$v"
        case "$lease_basis" in *" $v "*) ;; *) run_ledger_refuse "$series" "$k" '닫힌 어휘'; return 2 ;; esac ;;
      stage-lease:관측)
        run_ledger_observed_ok "$v" || { run_ledger_refuse "$series" "$k" '관측 모양'; return 2; } ;;
      stage-lease:단계)
        phase="$v"
        case "$v" in rest|burst|-) ;; *) run_ledger_refuse "$series" "$k" '닫힌 어휘'; return 2 ;; esac ;;
      'stage-lease:단계 출처')
        psrc="$v"
        case "$v" in declared|absent|expired|corrupt|-) ;; *) run_ledger_refuse "$series" "$k" '닫힌 어휘'; return 2 ;; esac ;;
      stage-lease:문턱)
        # Not `RUN_LEDGER_BP_RE`: that stops at 1.0000 and a threshold need not.
        thr="$v"
        if [ "$v" != "-" ] && ! [[ $v =~ ^[0-9]+\.[0-9]{4}$ ]]; then
          run_ledger_refuse "$series" "$k" '「-」 또는 I.FFFF 모양'; return 2
        fi ;;
      stage-wait:그룹)
        case "$v" in
          -) ;;
          org:*) [[ $v =~ $RUN_LEDGER_ORG_RE ]] || { run_ledger_refuse "$series" "$k" 'org:<16 소문자 hex>'; return 2; } ;;
          acct:*) run_ledger_account_ok "${v#acct:}" || { run_ledger_refuse "$series" "$k" 'acct:<계정 id>'; return 2; } ;;
          *) run_ledger_refuse "$series" "$k" '그룹 모양'; return 2 ;;
        esac ;;
      stage-wait:까지)
        if [ "$v" != "-" ] && ! [[ $v =~ $RUN_LEDGER_ISO_RE ]]; then
          run_ledger_refuse "$series" "$k" 'YYYY-MM-DDTHH:MM:SSZ 모양'; return 2
        fi ;;
      stage-wait:근거)
        basis="$v"
        case "$wait_reason" in *" $v "*) ;; *) run_ledger_refuse "$series" "$k" '닫힌 어휘'; return 2 ;; esac ;;
      stage-wait:호스트)
        if [ "$v" != "-" ] && ! [[ $v =~ $RUN_LEDGER_HOST_RE ]]; then
          run_ledger_refuse "$series" "$k" '「-」 또는 「포화 ratio=<정수> ncpu=<정수> 표본=YYYY-MM-DDTHH:MM:SSZ」 모양'; return 2
        fi ;;
      'stage-wait:기록 시각')
        [[ $v =~ $RUN_LEDGER_ISO_RE ]] || { run_ledger_refuse "$series" "$k" 'YYYY-MM-DDTHH:MM:SSZ 모양'; return 2; } ;;
      'stage-wait:답 운반')
        case "$v" in
          ''|*[!0-9]*|0*) run_ledger_refuse "$series" "$k" '원장 줄 번호'; return 2 ;;
        esac ;;
    esac
  done
  # THE PAIRING RULES. A seat grant is the one grant without an account, and an
  # account on a wait is the one that is already bound, or the donor a pinned
  # account's borrow wait names — stated here so that holds on the row without
  # leaning on how the router happens to behave today.
  case "$series:$basis" in
    stage-lease:single-seat|stage-lease:shift-seat-fallback) seat=1 ;;
    stage-wait:resume-bound-exhausted|stage-wait:resume-bound-no-room|stage-wait:resume-bound-borrowed|stage-wait:pinned-borrowed) bound=1 ;;
  esac
  if [ "$series" = "stage-lease" ]; then
    if { [ "$seat" = "1" ] && [ "$acct" != "-" ]; } || { [ "$seat" = "0" ] && [ "$acct" = "-" ]; }; then
      run_ledger_refuse "$series" '계정' '좌석 근거일 때만 「-」'; return 2
    fi
  else
    if { [ "$bound" = "1" ] && [ "$acct" = "-" ]; } || { [ "$bound" = "0" ] && [ "$acct" != "-" ]; }; then
      run_ledger_refuse "$series" '계정' '재개 구속 원인이나 차용 대기일 때만 값'; return 2
    fi
  fi
  # The cost and its source come from one admission or from none: both `-`, or
  # neither.
  if { [ "$cost" = "-" ] && [ "$csrc" != "-" ]; } || { [ "$cost" != "-" ] && [ "$csrc" = "-" ]; }; then
    run_ledger_refuse "$series" '비용 출처' '「비용」 과 함께만 「-」'; return 2
  fi
  # The phase and its source come from one `order` or from none, and only a
  # rest ordering carries a threshold.
  if [ "$series" = "stage-lease" ]; then
    if { [ "$phase" = "-" ] && [ "$psrc" != "-" ]; } || { [ "$phase" != "-" ] && [ "$psrc" = "-" ]; }; then
      run_ledger_refuse "$series" '단계 출처' '「단계」 와 함께만 「-」'; return 2
    fi
    if [ "$thr" != "-" ] && [ "$phase" != "rest" ]; then
      run_ledger_refuse "$series" '문턱' '「단계=rest」 일 때만 값'; return 2
    fi
  fi
  # THE LENGTH, MEASURED ON THE WORST FRAME. `교대=999` in front, the 64-hex
  # `prev=` behind, the newline — and eight bytes more, because the shift number
  # has no bound of its own and those eight cover it to eleven digits. Then once
  # more with the real shift number, so the gate's cap `die` cannot be reached
  # by these two series at all.
  worst="- \`$series\` | 교대=999"
  for f in "$@"; do worst="$worst | $f"; done
  run_row_bytes_of_body_into n "$worst"
  if [ $((n + 8)) -gt "$RUN_ROW_MAX" ]; then
    run_ledger_refuse "$series" '(행 전체)' "최악 틀 ${n}+8 바이트가 상한 ${RUN_ROW_MAX} 를 넘는다"; return 2
  fi
  local rb
  run_row_body_into rb "$series" "$@"
  run_row_bytes_of_body_into n "$rb"
  if [ "$n" -gt "$RUN_ROW_MAX" ]; then
    run_ledger_refuse "$series" '(행 전체)' "${n} 바이트가 상한 ${RUN_ROW_MAX} 를 넘는다"; return 2
  fi
  return 0
}

sig_sha12() {
  # sig_sha12 — the first twelve hex characters of stdin's sha256.
  shasum -a 256 | cut -c1-12
}

failure_signature() {
  # failure_signature <종류> <종단 부류> <stream file|-> <진척> [<원인 단서>]
  # — the `실패 서명` field of a `stage-result` row,
  # `<종류>/<종단 부류>/<원인>/<진척>`. The gate's row writer and every row
  # writer of this driver call it, so the two paths spell one failure alike.
  #
  # THE CAUSE, the first that applies:
  #   - a `공허한 성공` with a clue: the clue is the unmet headings, one per
  #     line, and the cause is the sha256-12 of them sorted (an empty list
  #     gives no cause from here);
  #   - any other clue: the clue itself — the approval id an attempt was
  #     re-attached with, or the halt record's id;
  #   - the stream's LAST `is_error:true` result event, not its last result
  #     line: its text with request ids, uuids and ISO times removed, as a
  #     sha256-12. A usage-limit envelope (`api_error_status` 429,
  #     `usage_limit_reached`) is `-`: the window is not a defect of the stage;
  #   - otherwise `-`.
  # `-` never counts as the same failure (`same_failure_reason`).
  local k="${1:--}" cls="${2:--}" stream="${3:--}" prog="${4:--}" clue="${5:-}" cause='-' ev txt
  if [ -n "$clue" ]; then
    if [ "$cls" = "공허한 성공" ]; then
      txt=$(printf '%s\n' "$clue" | awk 'NF' | LC_ALL=C sort)
      [ -z "$txt" ] || cause=$(printf '%s\n' "$txt" | sig_sha12)
    else
      cause=$(printf '%s' "$clue" | tr -d '|/\n' | cut -c1-64)
      [ -n "$cause" ] || cause='-'
    fi
  fi
  if [ "$cause" = "-" ] && [ "$stream" != "-" ] && [ -f "$stream" ]; then
    ev=$( { grep -F '"is_error":true' "$stream" 2>/dev/null || true; } | tail -1)
    if [ -n "$ev" ]; then
      case "$ev" in
        *'"api_error_status":429'*|*usage_limit_reached*) : ;;
        *)
          txt=$(printf '%s' "$ev" | jq -r '(.result // .error // .message // empty) | tostring' 2>/dev/null) || txt=''
          [ -n "$txt" ] || txt=$ev
          cause=$(printf '%s' "$txt" \
            | sed -E 's/req_[A-Za-z0-9]+//g; s/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}//g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+(Z|[+-][0-9:]+)?//g' \
            | sig_sha12) ;;
      esac
    fi
  fi
  printf '%s/%s/%s/%s' "$k" "$cls" "$cause" "$(printf '%s' "$prog" | tr -d '|/\n')"
}

same_failure_reason() {
  # same_failure_reason <signature> <signature> — true when both are set, equal
  # in all four parts, and the cause is not `-`.
  #
  # A MALFORMED HALT RECORD TWICE IS THE SAME FAILURE whatever the stage did in
  # between: when both causes are the hash of the fixed clue
  # `중단 기록 형식 결함`, only `<종류>/<종단 부류>/<원인>` is compared and the
  # progress is left out. The driver's `same_failure_rows` and the gate's
  # `gate_continuation_argv` both call this, so the two paths compare alike.
  [ -n "$1" ] && [ -n "$2" ] || return 1
  local rest=${1#*/}; rest=${rest#*/}
  local cause=${rest%%/*} fmt a b
  fmt=$(printf '%s\n' '중단 기록 형식 결함' | sig_sha12)
  if [ "$cause" = "$fmt" ]; then
    a=${1%/*}; b=${2%/*}
    [ "$a" = "$b" ]
    return $?
  fi
  [ "$1" = "$2" ] || return 1
  [ "$cause" != "-" ]
}

row_signature() {
  # row_signature <dispatch id> <종류> <종단 부류> <worktree|-> <report|-> [<clue>]
  # — `실패 서명` for a row this driver writes about that dispatch: its own
  # stream, the progress of its kind, and the halt record's id as the clue of
  # a halt when the caller passes none.
  #
  # EVERY `stage-result` ROW THIS DRIVER WRITES ABOUT A CLASSIFIED ATTEMPT TAKES
  # ITS SIGNATURE HERE, so this is also where the driver settles a malformed
  # halt record: the record is moved aside (`halt_record_settle_malformed`) and
  # the clue is the fixed `중단 기록 형식 결함`, ahead of every clue a caller
  # passes.
  local clue="${6:-}"
  if [ "$3" = "공허한 성공" ] && halt_record_format_clue "$1" >/dev/null; then
    halt_record_settle_malformed "$1" >/dev/null || true
    clue='중단 기록 형식 결함'
  fi
  [ -n "$clue" ] || [ "$3" != "의도된 park" ] || clue="$1#$(stage_attempt_pinned "$1" 2>/dev/null || true)"
  failure_signature "$2" "$3" "$(stage_log_path "$1" 2>/dev/null || printf -)" "$(stage_progress_of "$2" "$4" "$5")" "$clue"
}

same_failure_rows() {
  # same_failure_rows <fixed string>... — prints the `실패 서명` of the last
  # `stage-result` row carrying every string and returns 0 when the row before
  # it, chosen the same way, has the same signature with a cause other than
  # `-`; returns 1 otherwise. The ledger is the record, so a resumed driver
  # reads what the attempts before the cut ended as.
  local rows f a b
  rows=$( { run_section_rows 'stage-result' || true; } )
  for f in "$@"; do
    rows=$(printf '%s\n' "$rows" | { grep -F -- "$f" || true; })
  done
  rows=$(printf '%s\n' "$rows" | awk 'NF' | tail -2 | awk '
    { v = ""; n = split($0, p, / \| /)
      for (i = 1; i <= n; i++) if (index(p[i], "실패 서명=") == 1) v = substr(p[i], length("실패 서명=") + 1)
      sub(/[ |]+$/, "", v); print (v == "" ? "-" : v) }')
  a=$(printf '%s\n' "$rows" | awk 'NR == 1'); b=$(printf '%s\n' "$rows" | awk 'NR == 2')
  same_failure_reason "$a" "$b" || return 1
  printf '%s' "$b"
}

stage_progress_of() {
  # stage_progress_of <종류> <worktree|-> <report|-> — the `<진척>` part of a
  # signature: the tree's short HEAD for an implementation or the lead fix, the
  # report's sha256-12 for a review, the design document's for a design, audit
  # or re-convergence stage, and `-` when there is nothing to measure.
  local h=''
  case "$1" in
    implement|lead-fix)
      [ "$2" != "-" ] && [ -d "$2" ] && h=$(cd "$2" 2>/dev/null && git rev-parse --short HEAD 2>/dev/null) || h='' ;;
    review)
      [ "$3" != "-" ] && [ -f "$3" ] && h=$(sig_sha12 < "$3") || h='' ;;
    design|audit|reconverge)
      [ -n "${DOC:-}" ] && [ -f "$DOC" ] && h=$(sig_sha12 < "$DOC") || h='' ;;
  esac
  printf '%s' "${h:--}"
}

run_ledger_refuse() {
  # run_ledger_refuse <계열> <필드> <규칙> — the one stderr line of a refusal.
  # The value is not echoed: what was refused may be exactly the organisation
  # uuid or the email this check exists to keep off every surface.
  printf '%s [run][거부] %s: 필드 「%s」 가 %s 에 맞지 않는다 — 행을 쓰지 않는다\n' "$(now_iso)" "$1" "$2" "$3" >&2
}

ledger_row() {
  # ledger_row <계열> <field=value> ...
  #
  # THIS IS A SECOND WRITER FOR THE SAME FILE, and it went through none of the
  # floors the gate's writer applies. The one that matters here is field
  # normalization: `|` separates fields and a newline ends the row, so a value
  # carrying either SPLICES the grammar — and the values reaching this function
  # come from the design document (`선행`, `선언 파일 집합`) and from model
  # output, where a pipe in Korean prose is ordinary. A spliced `segment` row is
  # not merely ugly: every reader splits the row text on `|`, and the greedy
  # `id=` extraction then takes the LAST match, so the row changes which segment
  # it is about.
  #
  # THE DUPLICATION IS DELIBERATE AND CARRIES AN OBLIGATION. Routing this writer
  # through `gate.sh act --kind segment` is the structural repair, and it cannot
  # be made here: kickoff's declaration path writes `segment` rows BEFORE the
  # gate requires one to exist, and inverting that order collides with the floor
  # that refuses to dispatch a stage into a segment with no row. So the transform
  # is copied, and the copy is marked on BOTH sides — a change to
  # `gate_append`'s normalization that is not made here silently splits the two
  # paths again. The copy covers the whole transform: the key half takes the
  # same two maps as the value, and every argument is mapped as a whole before
  # it is split, so one without `=` — which skipped the split and went in raw —
  # cannot carry a pipe or a newline into the row either.
  #
  # The length check measures the row with its `prev=` field, which every row
  # this writer appends carries, so anything this path accepts would also fit
  # through the gate's: the two writers cannot disagree about what fits.
  local series="$1"; shift
  # `리뷰 정책` IS INHERITED AND NOT DEFAULTED, so this writer carries it forward
  # the way the gate's segment arm does. Without the carry, one ordinary state
  # transition erases a value an earlier row set, every later resolution falls to
  # the strict default, and no surface says why the merge was refused.
  #
  # THE CARRY IS ON THIS FIELD ONLY. `워크트리` is required on every row the gate
  # accepts and therefore cannot be erased, and putting a required field into an
  # inheritance loop creates a branch that never runs — whose existence teaches
  # the next reader that the field is optional.
  #
  # THIS PATH RUNS. The fleet dispatcher starts this driver as a program for a
  # backlog record, and every `segment` row of such a run — the planned rows, the
  # merge row, the PR-cutpoint terminal row — is written here. A row that drops
  # the field here sends that run's merge to the strict default with no surface
  # saying why, exactly as the gate's arm would.
  #
  # `머지 순서` IS CARRIED THE SAME WAY, LESS THIS ROW'S `선행`. A token the row
  # names in `선행` has moved from the merge-order kind to the implementation
  # kind, so it is taken out of the carried value: one row never names a token
  # in both lists, and the union of the two only ever grows. The gate's segment
  # arm carries it with the same subtraction; this writer has none of the
  # gate's floors, so the carry's shape and `plan_dep_floor` are what keep the
  # two properties on a fixed-graph ledger. An empty remainder is not written.
  if [ "$series" = "segment" ]; then
    local _rid="" _has=0 _hasmo=0 _pre="" _prev="" _pv _a _t _mo
    for _a in "$@"; do
      case "$_a" in
        id=*) _rid="${_a#id=}" ;;
        '리뷰 정책='*) _has=1 ;;
        '머지 순서='*) _hasmo=1 ;;
        '선행='*) _pre=$(dep_tokens "${_a#선행=}") ;;
      esac
    done
    if [ -n "$_rid" ] && [ -n "${LEDGER:-}" ] && { [ "$_has" = "0" ] || [ "$_hasmo" = "0" ]; }; then
      _prev=$( { grep -E '^- `segment`' "$LEDGER" 2>/dev/null | grep -F "id=$_rid " || true; } | tail -1)
    fi
    if [ "$_has" = "0" ] && [ -n "$_prev" ]; then
      _pv=$(printf '%s' "$_prev" | tr '|' '\n' | sed -n 's/^ *리뷰 정책=//p' | sed 's/[[:space:]]*$//' | tail -1)
      [ -n "$_pv" ] && set -- "$@" "리뷰 정책=$_pv"
    fi
    if [ "$_hasmo" = "0" ] && [ -n "$_prev" ]; then
      _pv=$(printf '%s' "$_prev" | tr '|' '\n' | sed -n 's/^ *머지 순서=//p' | sed 's/[[:space:]]*$//' | tail -1)
      _mo=""
      for _t in $(dep_tokens "$_pv"); do
        case " $_pre " in *" $_t "*) continue ;; esac
        _mo="${_mo:+$_mo, }슬라이스 $_t"
      done
      [ -n "$_mo" ] && set -- "$@" "머지 순서=$_mo"
    fi
  fi
  # EVERY ROW THIS WRITER APPENDS IS ON THE CHAIN: `run_chained_append` takes
  # the ledger lock and puts the sha256 of the row before it in `prev=`, the
  # same frame the gate's writer uses, so a fixed-graph ledger passes
  # `gate_chain_verify` and a reader of another run's ledger can trust the rows
  # it walks. `stage-lease` and `stage-wait` are handled apart only because the
  # gate writes the same two series: they take `run_ledger_series_check` and the
  # gate's row body (`run_row_body`), so a row both writers can put on one
  # ledger is the same bytes. Every other series keeps the normalization below.
  # A refusal is 2 and no row; a failed append is a lost row, which this writer
  # answers the way it answers every other lost row.
  case "$series" in
    stage-lease|stage-wait)
      local _body _rc=0
      run_ledger_series_check "$series" "$@" || return 2
      run_row_body_into _body "$series" "$@"
      run_chained_append "$_body" || _rc=$?
      [ "$_rc" = "0" ] || die "원장 행을 쓰지 못했습니다 (rc=${_rc}, 계열 ${series}) — 기록 없는 행위는 수행하지 않습니다"
      return 0 ;;
  esac
  local line="- \`$series\`"
  local f k v n longest lmax fl idx side
  for f in "$@"; do
    f=$(printf '%s' "$f" | tr '|' '/' | tr '\n\r' '  ')
    case "$f" in
      *=*) k="${f%%=*}"; v="${f#*=}"
           k=$(printf '%s' "$k" | tr '|' '/' | tr '\n\r' '  ')
           v=$(printf '%s' "$v" | tr '|' '/' | tr '\n\r' '  ')
           f="$k=$v" ;;
    esac
    line="$line | $f"
  done
  n=$(printf '%s | prev=%s\n' "$line" \
        "0000000000000000000000000000000000000000000000000000000000000000" | wc -c | tr -d ' ')
  if [ "$n" -gt "$RUN_ROW_MAX" ]; then
    # THE CAP SPILLS BEFORE IT DIES, AND THE SPILL LIVES HERE RATHER THAN IN THE
    # CALLERS. The `die` prescribed an action with no actor: by the time the
    # writer sees the row, the caller that assembled it is gone. Wiring each
    # caller instead repeats the same omission for every writer added later —
    # measured, in this file: `declared_field_for_row` bounded the DECLARED set
    # and the escape row two fields over stayed unbounded, so an escape in a
    # segment with a long declaration killed the driver on the `park` path, and
    # `park` is the escape hatch that path exists to reach.
    #
    # Only fields over the per-field budget move, so a row that is merely wide
    # keeps every byte it had. A sidecar that cannot be written clips without a
    # pointer rather than ending the run — a sidecar failure ending the run is
    # the very shape being removed here, which is why
    # `declared_field_for_row` already treats its own the same way.
    #
    # THE POINTER REPLACES THE VALUE HERE RATHER THAN FOLLOWING A PREVIEW, which
    # is the one place this differs from `declared_field_for_row`. That one
    # bounds a field in a row that still fits; this runs only when the row does
    # NOT fit, so keeping a 300-byte preview per field is what put it over in the
    # first place — measured on the escape row, whose three bounded fields came
    # to 1035 bytes and re-spilled to exactly the same size.
    #
    # A value that ALREADY carries a pointer keeps that one instead of getting a
    # second sidecar. The caller bounded it on purpose and its preview is what
    # has to go, not its whole value written twice.
    line="- \`$series\`"
    idx=0
    for f in "$@"; do
      idx=$((idx + 1))
      f=$(printf '%s' "$f" | tr '|' '/' | tr '\n\r' '  ')
      case "$f" in
        *=*) k=$(printf '%s' "${f%%=*}" | tr '|' '/' | tr '\n\r' '  ')
             v=$(printf '%s' "${f#*=}" | tr '|' '/' | tr '\n\r' '  ')
             fl=$(printf '%s' "$v" | wc -c | tr -d ' ')
             if [ "${fl:-0}" -gt "$RUN_FIELD_MAX" ]; then
               case "$v" in
                 *' (전체: '*')')
                   f="$k=(전체: ${v##*' (전체: '}" ;;
                 *)
                   side=$(run_row_sidecar "$series" "$idx" "$v")
                   if [ -n "$side" ]; then
                     f="$k=(전체: $side)"
                   else
                     f="$k=$(run_row_safe "$v" "$RUN_FIELD_MAX")"
                   fi ;;
               esac
             else
               f="$k=$v"
             fi ;;
      esac
      line="$line | $f"
    done
    n=$(printf '%s | prev=%s\n' "$line" \
          "0000000000000000000000000000000000000000000000000000000000000000" | wc -c | tr -d ' ')
  fi
  if [ "$n" -gt "$RUN_ROW_MAX" ]; then
    # STILL OVER AFTER EVERY UNBOUNDED FIELD MOVED OUT. That is a row with too
    # many fields rather than one long field, and nothing at this layer can fix
    # it — so the backstop stays, naming the field and the party that can.
    longest=""; lmax=0
    for f in "$@"; do
      fl=$(printf '%s' "$f" | wc -c | tr -d ' ')
      if [ "${fl:-0}" -gt "$lmax" ]; then lmax="$fl"; longest="${f%%=*}"; fi
    done
    die "원장 행이 상한을 넘습니다 (${n} > ${RUN_ROW_MAX} 바이트, 계열 ${series}) — 가장 긴 필드는 「${longest:-미상}」(${lmax} 바이트)입니다. 이 자리에서는 줄일 수 없으므로 이 행을 만드는 호출부가 전체 값을 런 디렉터리 아래 사이드카로 빼고 행에는 경계 있는 형태만 실어야 합니다"
  fi
  local _rc=0
  run_chained_append "$line" || _rc=$?
  [ "$_rc" = "0" ] || die "원장 행을 쓰지 못했습니다 (rc=${_rc}, 계열 ${series}) — 기록 없는 행위는 수행하지 않습니다"
  # The pair cleanup after a stage termination folds its status, so this
  # function still returns what the document-hash row returned.
  [ "$series" != "stage-result" ] || { driver_pair_drain_row "$@" || true; }
  [ "$series" != "stage-result" ] || driver_doc_hash_row "$@"
}

driver_pair_drain_row() {
  # driver_pair_drain_row <the stage-result row's fields> — after a stage
  # termination this driver recorded, the open pair cleanups of that dispatch,
  # called through the gate's own `gate_pair_drain stage` — the function the
  # gate's stage recorder calls for a stage it terminated, so a pair both
  # writers see is called once (the start row decides who calls it).
  #
  # The dispatch id is the row's `파견 id=`, cut at `#`. A row without one (the
  # S9 apply handoff, which never runs an act through the gate and so can have
  # opened no pair) and a ledger with no unstarted open of that id return at
  # once without sourcing the gate, so a run that uses no pairs pays nothing.
  local a did=""
  [ -n "${LEDGER:-}" ] && [ -f "$LEDGER" ] && [ -f "$ORCH_DIR/pair-residue.awk" ] || return 0
  for a in "$@"; do
    case "$a" in '파견 id='*) did="${a#파견 id=}" ;; esac
  done
  did="${did%%#*}"
  [ -n "$did" ] || return 0
  [ -n "$(LC_ALL=C awk -v mode=pending -v disp="$did" -f "$ORCH_DIR/pair-residue.awk" "$LEDGER" 2>/dev/null)" ] \
    || return 0
  run_gate_call gate_pair_drain stage "$did" >/dev/null 2>&1 || true
  return 0
}

driver_doc_hash_row() {
  # driver_doc_hash_row <the stage-result row's fields> — after a stage
  # termination this driver recorded, the design document's digest as it is
  # now, in the gate's `문서 해시` row shape and under the gate's key (the
  # segment, or the stage for a run-scope stage). A stage may rewrite the
  # document within the run, and a reader of the ledger takes the latest digest
  # a run RECORDED; a fixed-graph run that recorded only its starting digest
  # would leave that reader a document that is no longer there.
  #
  # The same (stage, value) pair is written once, whichever writer wrote it:
  # the gate's stage recorder writes the same row for a stage it terminated.
  # The test reads the two fields wherever they sit in the row, since the gate
  # may put a field of its own in front of them.
  local a seg="" st="" key cur
  [ -n "${DOC:-}" ] && [ -f "$DOC" ] && [ -n "${LEDGER:-}" ] || return 0
  for a in "$@"; do
    case "$a" in
      세그먼트=*) seg="${a#세그먼트=}" ;;
      스테이지=*) st="${a#스테이지=}" ;;
    esac
  done
  if [ -n "$seg" ] && [ "$seg" != "-" ]; then key="$seg"; else key="$st"; fi
  [ -n "$key" ] || return 0
  cur=$(whole_digest 2>/dev/null || true)
  [ -n "$cur" ] || return 0
  if LC_ALL=C awk -v k="| 스테이지=$key 이후 |" -v v="| sha256=$cur |" '
       index($0, "- `문서 해시` ") == 1 && index($0, k) && index($0, v) { f = 1 }
       END { exit !f }' "$LEDGER" 2>/dev/null; then
    return 0
  fi
  ledger_row '문서 해시' "스테이지=$key 이후" "sha256=$cur" \
    "동결값=$(manifest_field '요소' '설계 문서 전체 sha256')" "관측=$(now_iso)"
}

run_row_sidecar() {
  # run_row_sidecar <계열> <필드 순번> <값> — the whole value beside the run,
  # printing the path it landed at and NOTHING when it could not be written.
  #
  # The field ordinal names the file so two long fields in one row do not
  # overwrite each other, and an ordinal already taken is raised until one is
  # free — a series writes many rows over a night and the second row's field 3 is
  # not the first row's. Separators in the series name are folded because the
  # name becomes a filename here.
  local series="$1" idx="$2" v="$3" base side
  [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR" ] || return 0
  base="$RUN_DIR/row.$(printf '%s' "$series" | tr ' /' '--')"
  side="$base.$idx"
  while [ -e "$side" ]; do
    idx=$((idx + 1))
    side="$base.$idx"
  done
  printf '%s\n' "$v" > "$side" 2>/dev/null || return 0
  printf '%s' "$side"
}

ledger_last() {
  # ledger_last <계열> <key> — last value for a key in the newest matching row.
  #
  # The trailing blanks are the ` | ` separator's, not the value's: every row
  # ends in a `prev=` field, so no key read here is the last field of its row.
  local series="$1" key="$2"
  grep -E "^- \`$series\`" "$LEDGER" 2>/dev/null | tail -1 \
    | tr '|' '\n' | sed -n "s/^ *$key=//p" | sed 's/ *$//' | tail -1
}

# ---------------------------------------------------------------------------
# Reading THIS run's rows back.
#
# `ledger_last` above is unscoped on purpose — it answers about the newest row
# of a series whoever wrote it. The questions below are about one run id, and
# the ledger is keyed by DOCUMENT: every run of that document appends to the
# same file under its own `## 실행` heading. An unscoped read of `segment`
# therefore answers with a different night's segments, and a guard built on one
# would refuse the second run of every document that ever completed a first.
# ---------------------------------------------------------------------------
run_section_rows() {
  # run_section_rows <계열>... — rows of those series inside this run's block,
  # in ledger order. More than one series interleaves them as they were written,
  # which is what a reader that resets on one series and counts another needs.
  #
  # `awk` with string equality and no regex, which is the form this repository
  # already established for Korean keys: a Korean heading handed to a regex
  # engine is the construction that had to be rewritten once after failing on
  # one CI leg and nowhere else.
  #
  # `LEDGER_SCOPE` decides whether there is a block to find at all. Under `파일`
  # the whole file is this run's and the headings — if a fresh `ledger_init`
  # wrote any — carry no scoping meaning, so they are not consulted.
  #
  # An unset scope is resolved here rather than defaulted to `블록`. The driver
  # resolves it before its first read and the gate's main entry resolves it too,
  # but a reader the gate reaches on another path, or a test that sources this
  # file, may run before either, and the gate's ledger is `<run-id>.md` with no
  # `## 실행 ` heading: a `블록` default there would find no block and return no
  # rows, and every gate-side reader (the halt answers a person gave, a standing
  # refusal) would read an empty ledger.
  #
  # The series prefixes are joined with the unit separator (\037), not a
  # newline: BSD awk refuses a `-v` value holding a newline ("newline in
  # string") and the `2>/dev/null` below would turn that refusal into "no rows"
  # on every call on macOS.
  local ps="" s
  for s in "$@"; do ps="${ps}- \`$s\`"$'\037'; done
  [ -n "$LEDGER_SCOPE" ] || ledger_scope_resolve
  awk -v h="## 실행 $RUN_ID" -v ps="$ps" -v scope="${LEDGER_SCOPE:-블록}" '
    BEGIN { whole = (scope == "파일"); inblk = whole; np = split(ps, p, "\037") - 1 }
    !whole && $0 == h { inblk = 1; next }
    !whole && substr($0, 1, 3) == "## " { inblk = 0 }
    inblk { for (i = 1; i <= np; i++) if (index($0, p[i]) == 1) { print; break } }
  ' "$LEDGER" 2>/dev/null || true
}

run_dispatch_wait_summary() {
  # run_dispatch_wait_summary — the run-end report's `파견 대기` value, empty
  # when no wait was counted: `호스트 <n>건 <m>분 이상 · 계정 <n>건 <m>분 이상`,
  # a class with no case left out.
  #
  # A case is one lineage's run of consecutive `stage-wait` rows, ended by that
  # lineage's next `stage-lease` row or by the end of the ledger; a batch that
  # holds both classes is one case of each. `host-saturated` is the host class;
  # `group-exhausted`, `no-room`, `unknown-concurrency`, `fifo-yield`,
  # `pinned-borrowed` and every `resume-bound-*` are the account class; a row
  # with any other reason is not
  # counted and neither ends nor joins a batch. The minutes are the `기록 시각`
  # differences between neighbouring counted rows of one lineage, each added to
  # the earlier row's class, summed and floored to minutes — a lower bound,
  # since the wait after the last row of a batch is not measured. A row without
  # `기록 시각` gives no difference on either side.
  { run_section_rows 'stage-wait' 'stage-lease' || true; } | jq -R -s -r '
    def cls:
      if . == "host-saturated" then "h"
      elif . == "group-exhausted" or . == "no-room" or . == "unknown-concurrency"
           or . == "fifo-yield" or . == "pinned-borrowed" or startswith("resume-bound-") then "a"
      else null end;
    def ep: try fromdateiso8601 catch null;
    [ split("\n")[] | capture("^- `(?<s>[^`]+)`(?<rest>.*)$")
      | { s, f: ([ .rest | split("|")[] | sub("^ +"; "") | sub(" +$"; "")
                   | capture("^(?<k>[^=]+)=(?<v>.*)$") | { (.k): .v } ] | add // {}) } ]
    | reduce .[] as $r ({open: {}, last: {}, n: {h: 0, a: 0}, sec: {h: 0, a: 0}};
        ($r.f["계보"] // "") as $lin
        | if $r.s == "stage-lease" then .open[$lin] = {} | .last[$lin] = null
          elif $r.s == "stage-wait" then
            (($r.f["근거"] // "") | cls) as $c
            | if $c == null then .
              else
                (if (.open[$lin] // {})[$c] == true then .
                 else .n[$c] += 1 | .open[$lin] = ((.open[$lin] // {}) + {($c): true}) end)
                | (.last[$lin]) as $p
                | ((($r.f["기록 시각"] // "") | ep)) as $t
                | (if $p != null and $p.t != null and $t != null and $t > $p.t
                   then .sec[$p.c] += ($t - $p.t) else . end)
                | .last[$lin] = {c: $c, t: $t}
              end
          else . end)
    | [ (if .n.h > 0 then "호스트 \(.n.h)건 \(.sec.h / 60 | floor)분 이상" else empty end),
        (if .n.a > 0 then "계정 \(.n.a)건 \(.sec.a / 60 | floor)분 이상" else empty end) ]
    | join(" · ")' 2>/dev/null || true
}

run_segment_ids() {
  run_section_rows 'segment' | sed -n 's/.*id=\([^|]*\).*/\1/p' \
    | sed 's/[[:space:]]*$//' | sort -u
}

run_segment_field() {
  # run_segment_field <세그먼트 id> <key> — last row for that id wins, which is
  # the same append-only advance the gate's reader implements. Spelled as its
  # twin rather than reinvented: the two read one file, and a disagreement about
  # which row wins is a disagreement about what the run currently is.
  local sid="$1" key="$2"
  run_section_rows 'segment' \
    | { grep -F "id=$sid " || true; } | tail -1 \
    | tr '|' '\n' | sed -n "s/^ *$key=//p" | sed 's/[[:space:]]*$//' | tail -1
}

# ---------------------------------------------------------------------------
# In-flight guard.
#
# A run id is a KEY, not a name, and pointing a second invocation at one whose
# ledger already carries segments is not a resume — this driver has no resume.
# It plans from generation 1 again, and the re-plan is SILENT: the log reads
# `매니페스트 검사 통과` and `게이트 통과`, exactly as a first kickoff does.
#
# Measured: a run whose three segments had landed commits and open pull requests
# was re-planned under different ids, with a different branch naming rule, on a
# base the first plan never used — and a fresh worktree and branch were created
# to re-implement work that was already waiting to merge. It was killed 80
# seconds in; left alone it would have opened duplicate pull requests, and at a
# cutpoint of 머지 or above it would have reached somewhere irreversible.
#
# Refusing is the whole repair, and it is deliberately a REFUSAL rather than an
# automatic resume: what such an invocation should have done instead is a
# routing decision the driver cannot make for the caller. `--replan` is the
# caller saying the second plan was meant, which is what makes the two intents
# distinguishable at the call site without claiming a resume that does not
# exist.
# ---------------------------------------------------------------------------
check_inflight() {
  local ids n id st
  # A LEDGER WHOSE ROWS BELONG TO NO NAMEABLE RUN IS NOT AN EMPTY LEDGER. The
  # reader below can only answer about rows it can attribute, and answering 0 for
  # rows it cannot is the shape that let this guard pass on a run that already
  # held an open pull request. There is nothing to route on here, so it refuses.
  if [ "$LEDGER_SCOPE" = "불명" ]; then
    echo "run.sh: 원장 $LEDGER 에 세그먼트 행이 있는데 어느 런의 것인지 정할 수 없습니다" >&2
    echo "run.sh: 이 원장에는 「## 실행 <run-id>」 표제가 하나도 없고 파일 이름도 이 run-id 가 아닙니다 — 그 행들을 이 런의 것으로도 남의 것으로도 읽을 수 없으므로 거절합니다" >&2
    echo "run.sh: 새 run-id 로 부르거나, 이 원장의 행이 어느 런의 것인지 표제로 갈라 주세요" >&2
    exit 2
  fi
  ids=$(run_segment_ids)
  n=$(printf '%s\n' "$ids" | grep -c . || true)
  [ "${n:-0}" -gt 0 ] || return 0
  if [ "${REPLAN:-0}" = "1" ]; then
    warn "run-id $RUN_ID 의 원장에 이미 세그먼트 $n 개가 있습니다 — --replan 이 있으므로 다시 계획합니다"
    ledger_row '자율 승인' "kind=replan" "결정=이미 세그먼트가 있는 런을 다시 계획한다" \
      "기각된 대안=거절하고 호출부에 되돌린다" "등급=1" \
      "기준=호출부가 --replan 으로 두 번째 계획을 명시했다" \
      "되돌리는 법=--replan 없이 같은 run-id 로 다시 부르면 이 호출은 거절된다" \
      "근거=기존 세그먼트 $n 개"
    return 0
  fi
  echo "run.sh: run-id $RUN_ID 는 이미 계획된 런입니다 — 이 호출은 이어받기가 아니라 재계획입니다" >&2
  echo "run.sh: 이 드라이버에는 이어받기가 없습니다. 다음 스테이지를 라우팅하려면 gate.sh 의 act/exec 를 쓰고, 정말로 다시 계획하려면 --replan 을 붙이거나 새 run-id 로 부르세요" >&2
  for id in $ids; do
    st=$(run_segment_field "$id" '상태')
    echo "run.sh:   세그먼트 $id — 상태 ${st:-없음}" >&2
  done
  exit 2
}

# ---------------------------------------------------------------------------
# Volatile run directory. Process handles live here and NOWHERE else: a stale
# record and a stale process then die together, so pid reuse can never make the
# driver kill an unrelated live process. It is under XDG_STATE_HOME rather than
# TMPDIR because /var/folders is swept without a reboot, and "no record implies
# no process" must not be falsified by a sweep.
# ---------------------------------------------------------------------------
rundir_of_run_id() {
  # rundir_of_run_id <run-id> — the run directory for that id, or rc 2 when the
  # id is not a single directory name.
  #
  # THE FORMULA IS SPELLED ONCE, HERE. It used to be spelled at each of its two
  # uses, which was harmless while both ran after `RUN_ID` was assigned. The pin
  # hop changed that: it has to find `<run-dir>/plugin-pin` BEFORE `rundir_init`
  # has run, from a run id it read out of the manifest, so a third spelling
  # would have appeared in `gate.sh` — and the day two of the three drift, a run
  # pins one directory and reads another. `scripts/test-gate.sh` asserts that
  # this file holds exactly one occurrence of the literal.
  #
  # ONE FORMULA MEANS ONE PLACE TO CHECK THE INPUT, and the input stopped being
  # trusted when the hop started reading it. The id the hop passes comes from a
  # manifest header, which is caller-supplied bytes the header/body cross-check
  # has not yet compared and which no reader constrains to a character set — so
  # an id carrying `../` would concatenate into a directory anywhere on the host,
  # and the pin found there would choose the program that runs next.
  #
  # ONLY PATH ESCAPE IS REFUSED, NOT A SHAPE. The fixtures in this tree open runs
  # under ids like `R57` and `victim`, and a pattern for the ids the driver mints
  # would refuse those along with the attack. Rejecting `/`, `.` and `..` is
  # complete against escape on its own terms: `/` is the only component separator,
  # so an id without one names exactly one entry under the run root.
  local __rd
  rundir_of_run_id_into __rd "$1" || return 2
  printf '%s' "$__rd"
}

rundir_of_run_id_into() {
  # rundir_of_run_id_into <out-var> <run-id> — `rundir_of_run_id`, assigned to
  # <out-var> with builtins only; rc 2 and <out-var> untouched when the id is not
  # a single directory name. This is where the formula is spelled.
  case "$2" in
    ''|.|..) return 2 ;;
    */*) return 2 ;;
  esac
  printf -v "$1" '%s' "${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run/$2"
}

run_urgent_source() {
  # run_urgent_source <run-dir> — the `출처` value of the run's urgency marker
  # `<run-dir>/urgent`, or nothing when the run is not urgent. The marker is
  # three lines (`cc-run-urgent v1`, `출처=<…>`, `시각=<ISO 8601 UTC>`); a file
  # whose first line is not exactly `cc-run-urgent v1`, an empty file and
  # anything that is not a regular file read as not urgent, so an unknown
  # marker never puts one run ahead of another. A valid first line with no
  # `출처` line still reads as urgent, with the source `미상`. The driver, the
  # router's context and the person's mid-run mark command share this reading.
  local f="${1:-}/urgent" first src
  [ -n "${1:-}" ] && [ -f "$f" ] && [ ! -L "$f" ] && [ -s "$f" ] || return 0
  first=$(sed -n '1p' "$f" 2>/dev/null) || return 0
  [ "$first" = "cc-run-urgent v1" ] || return 0
  src=$(awk 'sub(/^출처=/, "") && $0 != "" { print; exit }' "$f" 2>/dev/null) || src=""
  printf '%s\n' "${src:-미상}"
}

run_urgent_mark() {
  # run_urgent_mark — on every entry, turn the manifest's `급한 런` row into the
  # run directory's urgency marker when the marker is absent. Written to a temp
  # file in the same directory and moved without overwriting, so whichever
  # writer is first (this entry, another entry, or a person's mid-run mark)
  # keeps its file; urgency is the same either way and only the source line is
  # the first writer's. A failure is a warning, never a stop.
  local src tmp
  [ -n "${MANIFEST:-}" ] && [ -n "${RUN_DIR:-}" ] || return 0
  # A memo with no `급한 런` row answers "not urgent" without the pipeline.
  if manifest_memo_on; then
    manifest_memo_all_into src "UR	"
    [ -n "$src" ] || return 0
  fi
  src=$(manifest_urgent_source 2>/dev/null) || src=""
  [ -n "$src" ] || return 0
  [ -e "$RUN_DIR/urgent" ] || [ -L "$RUN_DIR/urgent" ] && return 0
  tmp="$RUN_DIR/urgent.tmp.$$"
  if printf 'cc-run-urgent v1\n출처=%s\n시각=%s\n' "$src" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$tmp" 2>/dev/null; then
    mv -n "$tmp" "$RUN_DIR/urgent" 2>/dev/null || :
  fi
  rm -f "$tmp" 2>/dev/null || :
  return 0
}

rundir_init() {
  rundir_of_run_id_into RUN_DIR "$RUN_ID" \
    || die "런 id 에 경로 성분이 있습니다 — 런 디렉터리 이름은 한 칸이어야 합니다: $RUN_ID"
  # `digest/` IS A QUARANTINE, not a tidier layout. The gate's `--emit-digest`
  # write is graded by nothing, guarded by nothing and recorded in no ledger
  # field — so the directory it lands in is the whole of its containment. The
  # flag takes no path today and the gate derives one, which is what keeps that
  # containment from depending on a caller; the quarantine is what makes the
  # derivation safe to trust rather than the other way round.
  #
  # The run directory itself is the run's CONTROL PLANE: `done` stops the
  # watcher by existing, a stage's `.rc` is read back and laundered into a
  # ledger row's exit code, `ledger.lock` is what makes the hash-chained
  # ledger's mutual exclusion hold. Nothing owns this
  # subdirectory but the emission, so an ungraded write inside it can destroy
  # only a value the next caller re-derives anyway.
  #
  # `shared/` IS CREATED EMPTY AND NEVER FILLED HERE. The lead seat publishes a
  # generation under it (`shared/<gen>/`) by building it in a sibling temp
  # directory and renaming it in; the reader verifies each generation against
  # its own manifest on every read. Making the parent exist is the driver's
  # whole part — a publisher that had to `mkdir -p` its parent would be writing
  # one level above what the run directory guards allow it.
  # `halt/shift/` holds the halt records the gate writes for a routing shift
  # that stops one segment; the gate refuses to write one anywhere but a real
  # directory at that place, so the driver makes it with the rest.
  # A run directory that already holds all five is left as it is without a fork.
  [ -d "$RUN_DIR/halt/shift" ] && [ -d "$RUN_DIR/log" ] && [ -d "$RUN_DIR/digest" ] \
    && [ -d "$RUN_DIR/shared" ] \
    || mkdir -p "$RUN_DIR/halt" "$RUN_DIR/halt/shift" "$RUN_DIR/log" "$RUN_DIR/digest" "$RUN_DIR/shared"
  # The urgency marker the router reads, from the manifest's `급한 런` row, on
  # every entry and only when absent.
  run_urgent_mark
  LOG_FILE="$RUN_DIR/log/driver.log"
  spawn_drop_dead_waiters
  date -u +%s > "$RUN_DIR/started-at"
  # The lane this run opened in, and the orchestrator directory it actually
  # loaded. `config-dir` is tier 2 of `resolve_account`, and it is written HERE
  # — before any stage exists, so the tiers below it decide the value exactly
  # once and every later dispatch reads this file instead of re-deciding. That
  # is what keeps this run's default seat from moving while it runs.
  #
  # NEITHER FILE IS OVERWRITTEN WHEN IT ALREADY HOLDS A USABLE RECORD. A driver
  # restarting against a live run directory must not move the lane a running
  # stage is already spending.
  #
  # THE GUARD ASKS WHETHER A USABLE RECORD CAME BACK, NOT WHETHER A FILE EXISTS.
  # `[ ! -f ]` is false for a ZERO-BYTE record, so a driver that died between the
  # redirection and the `printf` left a file the restart then PRESERVED — and the
  # resolver reads an empty record as "absent" and falls through, so every
  # dispatch after that re-decides the lane from the environment and the machine
  # setting. That is the exact inverse of the reason tier 2 exists. Measured:
  # truncating the record with `: >` and re-running this function left it at zero
  # bytes, and the resolver then returned the default lane at rc=0.
  # `write_run_record` removes the window; the rewrite below recovers a record
  # already stuck in it.
  #
  # `[ -s ]` HERE IS A REDUNDANT COVER AND IS KEPT ONLY TO DECLARE THE INTENT.
  # What actually does the recovery is `lane_record_read` answering "genuinely
  # absent" for an empty record, which leaves `cur` empty and takes the rewrite
  # branch. Measured: swapping this back to `[ -f ]` leaves the suite green,
  # because the rewrite happens either way. Said plainly rather than left to read
  # as the load-bearing line, since a reader who trusts it would be relying on
  # nothing.
  #
  # AND AN EXISTING RECORD IS VALIDATED HERE RATHER THAN AT FIRST DISPATCH. A
  # record pointing at a directory that does not exist used to let `started-at`,
  # the EXIT trap, `check_grant`, `ledger_init` and `notify_probe` all run before
  # the run died — the failure belongs at init, where the operator is still
  # looking at it. The `die` on the refusal is a second redundant cover, and
  # measured as one: removing it still stops the run, because the resolver
  # immediately below meets the same broken record and its own `|| die` fires.
  # It is kept because it names the cause where the cause is, rather than as an
  # account-resolution failure three lines later.
  #
  # WHAT THIS DOES NOT DO is tell a planted record from an honest one. A record
  # naming a real directory validates whether the driver wrote it or a stage in
  # another run did; what closes that is the hook refusing writes into a run
  # directory that is not the writer's own. This check closes the broken record
  # and the truncated one, and those only.
  #
  # AND THE VALIDATION USED TO REFUSE THIS FUNCTION'S OWN WRITE. Reading an
  # existing record with `[ -d ]` while writing a new one with no check at all
  # is an asymmetry, not two independent decisions: tier 4 of the resolver hands
  # back `$HOME/.claude` unvalidated, so on a host that has never run the CLI the
  # first entry recorded a directory that does not exist — at rc=0, quietly — and
  # every entry after it met that record here and died. The gate runs this
  # function on EVERY entry, so what an operator saw was not "the install failed"
  # but "a run that worked once stops working", and the record survives a reboot
  # under XDG_STATE_HOME. The write side below now closes that asymmetry across
  # every reachable leg of the read predicate — see the block above the `mkdir`,
  # which enumerates the three legs, says which check closes which, and says why
  # the remaining one cannot be reached. The earlier form of this sentence said
  # it in the singular and it was true of one leg only.
  local cfg cur rc
  cur=""
  if [ -s "$RUN_DIR/config-dir" ]; then
    rc=0
    lane_record_read "$RUN_DIR/config-dir" "런 디렉터리의 기존 config-dir" \
      "이 런의 기본 좌석이 런 도중에 다른 레인으로 바뀝니다" || rc=$?
    if [ "$rc" = "1" ]; then
      # THE STOP IS RIGHT AND ITS SILENCE IS NOT. Refusing to fall back is what
      # the design asks for; what it does not ask for is that the refusal leave
      # nothing durable behind. `die` writes stderr and exits, and on the gate's
      # path this function runs BEFORE `ledger-path` is written — so an
      # unattended run that broke here left no ledger row, no park, and no
      # instruction for whoever reads in the morning. Nobody is watching stderr
      # at night, which makes that outcome observationally identical to the
      # silent failure the "fail loudly" rule exists to prevent. The rule's
      # "audible" means a durable record here, not a stream.
      #
      # So the STOP stays and only the SILENCE goes. A park is a stop, not a
      # fallback. Where a previous entry already wrote `ledger-path` the ledger
      # it names is adopted and the refusal lands as one `blocked` row — and
      # that is exactly the shape which produces this refusal, since the first
      # entry succeeds and only the ones after it meet the broken record. With
      # no such file the run has no ledger to write into and `die` alone is the
      # whole of what can be done.
      #
      # Where the ledger is found and how the row is written is `rundir_refuse`
      # and `rundir_ledger`, shared with the inventory refusals. This one does
      # not fold: its reason `게이트 park` is shared with rows the driver writes
      # for other causes, and folding on it would hide this refusal behind them.
      rundir_refuse "게이트 park" \
        "런 디렉터리의 레인 기록이 가리키는 디렉터리를 쓸 수 없습니다: $RUN_DIR/config-dir" \
        "rm \"$RUN_DIR/config-dir\"" \
        "런 디렉터리에 이미 있는 레인 기록을 쓸 수 없습니다 — 첫 디스패치까지 끌고 가지 않고 init 에서 멈춥니다."
    fi
    if [ "$rc" = "0" ]; then cur="$LANE_RECORD"; fi
  fi
  if [ -z "$cur" ]; then
    cfg=$(resolve_account) || die "계정 리졸버가 정지했습니다 — 런 디렉터리를 초기화할 수 없습니다"
    # SATISFY THE READ PREDICATE BEFORE RECORDING — ALL OF IT, NOT ONE LEG.
    # `lane_record_read` puts THREE predicates on the value: non-empty, free of
    # control characters, and a directory. An earlier form of this block carried
    # only `[ -d "$cfg" ] || mkdir -p "$cfg"` under a comment saying "the
    # asymmetry to remove is unvalidated-on-write / validated-on-read, and the
    # write side is here" — stated in the singular, unconditionally. It was one
    # leg of three, and it held only for absolute paths. Measured on the other
    # two legs, both reached through tier 1 (`CLAUDE_CONFIG_DIR`):
    #
    #   TAB in the value            first entry rc=0, second rc=1 ("제어 문자")
    #   relative path "rel-lane"    first entry rc=0 and the RELATIVE STRING is
    #                               what persists; entering from another cwd
    #                               gives rc=1
    #
    # Both reproduce the very regression this function was changed to remove: a
    # first entry that succeeds quietly and every entry after it dying on its
    # own record. So the two `case` arms below stand where the write happens.
    #
    # THE NEWLINE VALUE IS A SEPARATE FAILURE MODE, not a subset of the control
    # character one. `sed -n '1p'` truncates it silently, so the record names a
    # DIFFERENT path than the one written, the refusal reads "not a directory"
    # rather than "control character", and if the truncated prefix happens to be
    # a real directory there is no refusal at all — the run simply proceeds in
    # the wrong lane. Rejecting it on the write side means that shape is never
    # persisted in the first place.
    #
    # LEG (1), NON-EMPTY, IS UNREACHABLE and therefore not checked here: tiers
    # 1-3 all require `[ -n ]` before returning, and tier 4 returns at minimum
    # `/.claude`. Stating that is the point — an unchecked leg that cannot be
    # reached is not the same as one that was forgotten.
    #
    # THE CHECKS SIT HERE AND NOT IN `resolve_account`, and the reason is a
    # requirement rather than taste. Tier 1 has to return byte-identically to
    # what the single-tier form produced, so the resolver may not touch its
    # value at all. These arms do not touch it either — they stop the run.
    case "$cfg" in
      /*) : ;;
      *) die "레인 디렉터리는 절대 경로여야 합니다: $cfg — 상대 경로는 기록에 그대로 영속되고, 프로브의 한 줄 계약에서 마지막 필드로 다른 프로세스·다른 cwd 의 소비자에게 발행되므로 그쪽에서 해소할 수 없습니다" ;;
    esac
    case "$cfg" in
      *[[:cntrl:]]*) die "레인 디렉터리에 제어 문자가 있습니다: $cfg — 기록하면 다음 진입이 자기 기록을 거부하고, 개행은 기록을 읽는 쪽에서 조용히 절단되어 쓴 것과 다른 경로가 판정됩니다" ;;
    esac
    # MATERIALIZE BEFORE RECORDING. Measured with no `$HOME/.claude` present:
    # the first `rundir_init` returned rc=0 and the second rc=1; adding this
    # `mkdir -p` alone made both rc=0. Creating an empty directory is idempotent
    # and is what the CLI itself does on first use, so this adds no state the
    # tool would not have created anyway.
    #
    # THE MODE IS EXPLICIT BECAUSE THIS IS THE FIRST FILESYSTEM SIDE EFFECT the
    # unvalidated value gets. Only two tiers reach this `mkdir` with a value
    # nothing has checked — tier 1, which the resolver states outright it does
    # not validate, and tier 4; tiers 2 and 3 came through `lane_record_read`
    # and so already passed `[ -d ]`, which means `[ -d "$cfg" ]` is true and
    # this branch is not entered at all. The two `case` arms above narrow even
    # those two to absolute, control-character-free paths.
    #
    # The limitation on the mode is worth stating so the next reader does not
    # over-read it. On the tier 4 path it matters: tier 4 names the CLI's own
    # directory, the CLI creates that directory 0700, and the condition for this
    # arm to run is precisely that it does not exist yet — so the driver getting
    # there first is the normal path of this fix, and an umask-dependent 0755
    # would be a widening the CLI never chose. On the tier 1 path an operator
    # names their own lane and the existing lanes on a machine may well already
    # be 0755; `[ -d ]` is true for those and their mode is not touched. The
    # binding tier of the design says 0700 only about `vault/` and says nothing
    # at all about lane directory modes, so this is a safe default rather than a
    # conformance requirement.
    [ -d "$cfg" ] || ( umask 077; mkdir -p "$cfg" ) 2>/dev/null \
      || die "레인 디렉터리를 만들 수 없습니다: $cfg — 기록하면 다음 진입이 자기 기록을 거부하므로 여기서 멈춥니다"
    write_run_record "$RUN_DIR/config-dir" "$cfg" \
      || die "런 디렉터리에 레인 기록을 쓰지 못했습니다: $RUN_DIR/config-dir"
  fi
  if [ ! -s "$RUN_DIR/orchestrator-dir" ]; then
    write_run_record "$RUN_DIR/orchestrator-dir" "$ORCH_DIR" \
      || die "런 디렉터리에 오케스트레이터 기록을 쓰지 못했습니다: $RUN_DIR/orchestrator-dir"
  fi
  rundir_inventory_snapshot
}

# ---------------------------------------------------------------------------
# The run's routing record. One run is routed or it is not, and the record below
# is how every launch site — the driver's `stage_spawn`, the gate's
# `gate_launch_stage`, the supervisor and the router — finds out which. Each
# side opens the run with its own copy of this file: the driver runs the live
# checkout, the gate runs the pinned copy under the run directory, and the
# driver's child shells source the live gate. Three copies can differ, and a run
# that routes half its stages and seats the other half cannot be read in the
# morning.
#
# WRITTEN ONCE, AND ONLY BY THE ENTRY THAT ACTUALLY TOOK THE INVENTORY BASELINE,
# WHEN THAT BASELINE IS A REGULAR FILE. A run opened before this code existed
# already holds a regular `inventory.json` and no record; taking the record from
# "the baseline is a regular file" would route half of such a run once a newer
# copy entered it. Writing the record at every entry would do the same, and the
# older gate pinned to that run would then refuse every launch. Exclusive create
# under noclobber, so a second writer never rewrites it. A failed create leaves
# the run unrouted, on the seat — the safe side.
# ---------------------------------------------------------------------------
routing_guard_record() {
  # routing_guard_record <inventory path> — called from the take branch of
  # `rundir_inventory_snapshot` only, after the judge accepted the new baseline.
  [ -n "${RUN_DIR:-}" ] || return 0
  [ -f "$1" ] && [ ! -L "$1" ] || return 0
  ( set -C; printf '1\n' > "$RUN_DIR/routing-guard" ) 2>/dev/null || true
  return 0
}

# ---------------------------------------------------------------------------
# The run's CI layer record. The CI layer of the gate (the master reading, the
# rerun, match and label-ack acts, the CI values of `다음` and the CI refusal of
# a merge) needs only the ledger and the read credential, not the account
# inventory; it stands on every run the routing shift drives. A routed run has it
# through `routing-guard`. A run opened on a machine with no lane inventory takes
# an absent-mark baseline, gets no routing record, and gets this record instead,
# so its CI failures go to the rerun and the CI fix rather than to a park.
#
# WRITTEN ONCE, BY THE SAME TAKE BRANCH AND FOR THE SAME REASON AS THE ROUTING
# RECORD ABOVE: a run opened before this code existed reaches the judge with a
# baseline already in place and never enters the take branch, so it keeps the
# behaviour it was opened with. ONLY ON AN ABSENT-MARK BASELINE: a regular-file
# baseline already writes `routing-guard`, which stands the CI layer by itself.
# Exclusive create under noclobber; a failed create leaves the run without the
# CI layer, which is how such a run behaved before — the safe side.
# ---------------------------------------------------------------------------
ci_layer_record() {
  # ci_layer_record <inventory path> — called from the take branch of
  # `rundir_inventory_snapshot` only, right after `routing_guard_record`.
  local tgt=""
  [ -n "${RUN_DIR:-}" ] || return 0
  [ -L "$1" ] || return 0
  tgt=$(readlink "$1" 2>/dev/null) || return 0
  case "$tgt" in
    "$RUN_INVENTORY_ABSENT_MARK"*) ;;
    *) return 0 ;;
  esac
  ( set -C; printf '1\n' > "$RUN_DIR/ci-layer" ) 2>/dev/null || true
  return 0
}

run_routed() {
  # run_routed — true when this run's record says `1`. Every reader that used to
  # ask the build switch asks this instead; a run with no record is unrouted.
  local rec=""
  [ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/routing-guard" ] || return 1
  run_record_flag_into rec "$RUN_DIR/routing-guard"
  [ "$rec" = "1" ]
}

run_record_flag_into() {
  # run_record_flag_into <out-var> <file> — the file's first line with every
  # whitespace character removed, empty when it cannot be read: what
  # `head -1 <file> | tr -d '[:space:]'` prints, read with the builtin.
  local __rrf_l=''
  { IFS= read -r __rrf_l || :; } 2>/dev/null < "$2" || __rrf_l=''
  printf -v "$1" '%s' "${__rrf_l//[[:space:]]/}"
}

run_ci_layer() {
  # run_ci_layer — true when the CI layer stands on this run: every routed run,
  # and an unrouted run whose inventory baseline was absent at its take and that
  # no fixed-graph driver has entered.
  local rec=""
  run_routed && return 0
  [ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/ci-layer" ] && [ ! -e "$RUN_DIR/fixed-graph" ] || return 1
  run_record_flag_into rec "$RUN_DIR/ci-layer"
  [ "$rec" = "1" ]
}

hotfix_routing_check() {
  # hotfix_routing_check — 0 unless the manifest's plan reads `run_profile:
  # hotfix` and this run is not routed; then 1 with the reason on stdout. Only a
  # routed run has the merge-first path a hotfix plan's `선머지후리뷰` slices
  # run on, so an unrouted hotfix run would review before it merges.
  #
  # AFTER `rundir_init`, because the routing record is written inside it. At
  # `check_manifest` "no record yet" and "not routed" read the same; here both
  # are refused, the opposite of `routing_guard_check`, which lets a run with no
  # record through as unrouted. A plan without the key reads `standard`.
  #
  # A `reviewer` plan is refused the same way: its review-only segments are
  # planned by the routing shift alone, and the driver has no path that plans
  # them. A manifest that carries a `세그먼트 입양` row is refused too, with or
  # without a design document. Without one, only the routing shift binds an
  # adopted implementation step to the target its worktree belongs to, and the
  # driver's undeclared path would bind it to the home target. With one, an
  # enforcement-surface change a person makes on the adopted branch during the
  # run is approved only at the shift halt `강제 표면 승인`, and the fixed
  # driver has no shift to stand it: its merge would park the segment with no
  # place to answer. A `머지 입양` row is refused on the same terms: its review
  # obligation is issued by the gate's planning act, which only the routing
  # shift calls.
  local profile rec="없음" what=""
  [ -n "${MANIFEST:-}" ] && [ -f "$MANIFEST" ] || return 0
  profile=$(manifest_plan_field '.run_profile // "standard"')
  case "$profile" in
    hotfix) what="핫픽스 계획은" ;;
    reviewer) what="리뷰어 계획은" ;;
    *) [ -n "$(manifest_adoption_rows)$(manifest_merge_adoption_rows)" ] && what="입양 매니페스트는" ;;
  esac
  [ -n "$what" ] || return 0
  run_routed && return 0
  if [ -e "${RUN_DIR:-}/routing-guard" ]; then
    rec=$( { head -1 "$RUN_DIR/routing-guard" 2>/dev/null || true; } | tr -d '[:space:]')
    rec=${rec:-빈 값}
  fi
  printf '%s 라우팅 런에서만 기동합니다 — 런 라우팅 기록 %s' "$what" "$rec"
  return 1
}

routing_guard_check() {
  # routing_guard_check — 0 when the run's record and its inventory baseline
  # agree, 1 with the reason on stdout when they do not. No record passes (the
  # run is unrouted); a record of `1` passes only with a regular-file baseline;
  # every other pair refuses the launch. The caller writes the reason to the
  # ledger and parks the stage — a silent failure would be read as a crashed
  # stage and retried into the same refusal. A run that fleet launched on a lent
  # seat (`fleet-lane` present) is refused unless it is routed: an unrouted run
  # never asks the router and would take the seat without the lending checks.
  local rec="없음" snap="없음"
  if [ -e "${RUN_DIR:-}/routing-guard" ]; then
    rec=$( { head -1 "$RUN_DIR/routing-guard" 2>/dev/null || true; } | tr -d '[:space:]')
    rec=${rec:-빈 값}
  fi
  if [ -n "${RUN_DIR:-}" ] && [ -e "$RUN_DIR/fleet-lane" ] && [ "$rec" != "1" ]; then
    printf '대여 좌석 미라우팅 — 런 기록 %s, fleet-lane 기록 있음' "$rec"
    return 1
  fi
  if [ -f "${RUN_DIR:-}/inventory.json" ] && [ ! -L "${RUN_DIR:-}/inventory.json" ]; then
    snap="정규 파일"
  fi
  case "$rec:$snap" in
    없음:*|"1:정규 파일") return 0 ;;
  esac
  printf '라우팅 가드 어긋남 — 런 기록 %s, 스냅숏 %s' "$rec" "$snap"
  return 1
}

# ---------------------------------------------------------------------------
# The run's inventory baseline. `$RUN_DIR/inventory.json` holds exactly one of
# two forms: a mode-600 byte copy of the live inventory that passed the
# inventory check, or a symlink marking that no inventory existed. It is taken
# once per run directory and never re-taken while a usable form is there; the
# only way to re-take it is to remove the name.
# ---------------------------------------------------------------------------
# THE MARKER IS A SYMLINK WHOSE TARGET IS THIS CONSTANT FOLLOWED BY THE CONFIG
# ROOT THAT WAS JUDGED ABSENT. `/dev/null` is not a directory, so the target can
# never exist and the router's reader sees the name as absent. The constant, the
# two forms and the rule that the target begins with the constant and a `/` are
# frozen across plugin versions: the driver hops to the pinned copy only when a
# pin exists at its start, so a run pinned later by its first gate entry has its
# `rundir_init` and its stages' gate entries running different versions of this
# code.
readonly RUN_INVENTORY_ABSENT_MARK='/dev/null/cc-cmds-inventory-absent'
# Out-values of the functions below, the way `LANE_RECORD` is for
# `lane_record_read`: WHY and AT say why a judge or a take refused and where;
# PUB is what a take published; ROOT, ROOT_SRC, ROOT_VAL and LIVE are the config
# root this entry names and the live inventory under it.
RUN_INVENTORY_WHY=""
RUN_INVENTORY_AT=""
RUN_INVENTORY_PUB=""
RUN_INVENTORY_ROOT=""
RUN_INVENTORY_ROOT_SRC=""
RUN_INVENTORY_ROOT_VAL=""
RUN_INVENTORY_LIVE=""

rundir_ledger() {
  # rundir_ledger — the ledger a refusal row or a baseline row lands in, printed
  # on one line, or nothing. Always 0; never dies.
  #
  # ON THE GATE'S PATH THE LEDGER IS ALREADY KNOWN BEFORE THIS FUNCTION RUNS.
  # The gate sets `LEDGER` from the manifest ahead of `rundir_init`, and the
  # same entry's `run` row is appended to that path and creates the file when
  # the directory is there. So a directory that exists is the condition for the
  # gate's own row to land, and a run's first entry parks too instead of only
  # stopping. The path has to be absolute: a test shell that inherited a
  # relative `LEDGER` and then sourced the gate would otherwise write into the
  # repository's real `docs/pipeline-run/`.
  #
  # ELSEWHERE THE LEDGER COMES FROM `ledger-path`, which a previous gate entry
  # wrote; on the gate's path `rundir_init` runs BEFORE that file is written.
  # MOVING THIS CALL AFTER THE LEDGER INIT WOULD REMOVE THE CONDITION, and
  # it is not done here: the call site is `gate.sh`, which is outside this
  # change's declared file set.
  #
  # AND THE READ THAT FEEDS THE PARK IS NOT ALLOWED TO BE SILENT EITHER.
  # An earlier form was `lp=$(sed -n '1p' … 2>/dev/null) || lp=""`, which
  # folds "could not read" into "not there" — the exact anti-pattern
  # `lane_record_read` below was introduced to remove, reappearing in the
  # code whose only purpose is to make this stop durable. Measured: with
  # `ledger-path` at mode 000 the park did not stand and the ledger grew by
  # zero rows, quietly. The fallback stays (a park needs a ledger and there
  # may genuinely be none), but it stops being quiet, and the two failures
  # are told apart the same way `lane_record_read` tells them apart —
  # `[ -r ]` is "cannot open", the exit status is everything else. They call
  # for different actions in a morning audit.
  #
  # `gate_append` is the gate's function; see the exception written under the
  # chained row frame above.
  local lp="" rc
  if declare -F gate_append >/dev/null 2>&1 && [ -n "${BASE:-}" ]; then
    case "${LEDGER:-}" in
      /*)
        if [ -f "$LEDGER" ] || [ -d "$(dirname "$LEDGER")" ]; then
          printf '%s\n' "$LEDGER"
          return 0
        fi ;;
    esac
  fi
  if [ -s "$RUN_DIR/ledger-path" ]; then
    if [ ! -r "$RUN_DIR/ledger-path" ]; then
      warn "런 디렉터리의 원장 경로 기록을 읽을 수 없습니다: $RUN_DIR/ledger-path — park 를 세우지 못하고 정지만 남깁니다"
    else
      # `|| rc=$?` for the same reason as in `lane_record_read`: under
      # `set -e` a failed assignment ends the shell before the next line,
      # which would make this branch unreachable.
      rc=0
      lp=$(sed -n '1p' "$RUN_DIR/ledger-path" 2>/dev/null) || rc=$?
      if [ "$rc" != "0" ]; then
        lp=""
        warn "런 디렉터리의 원장 경로 기록을 읽는 중 실패했습니다(rc=$rc): $RUN_DIR/ledger-path — park 를 세우지 못하고 정지만 남깁니다"
      fi
    fi
  fi
  if [ -n "$lp" ] && [ -f "$lp" ] && [ -n "${BASE:-}" ]; then
    printf '%s\n' "$lp"
  fi
  return 0
}

rundir_row() {
  # rundir_row <계열> <field=value> ... — one row from `rundir_init`. Under the
  # gate it goes through `gate_append`, so it takes the ledger lock, `교대=` and
  # ` | prev=<sha256>` and the hash chain stays whole; outside the gate it is
  # `ledger_row`. A `park` row written here through `ledger_row` on the gate's
  # ledger would break that chain at that row for good.
  #
  # THIS FILE LEANS ON A FUNCTION NAME FROM `gate.sh`, and only behind
  # `declare -F`, which is the exception written under the chained row frame.
  # Callers always wrap the call in a subshell and guard it: `gate_append`
  # stops with `die` on a row it will not write.
  if declare -F gate_append >/dev/null 2>&1; then gate_append "$@"; else ledger_row "$@"; fi
}

rundir_refuse() {
  # rundir_refuse <사유> <관측> <재개명령> <정지문면> [접기]
  # 현재 셸의 단순 명령으로만 부른다: $( ), ( ), 파이프라인, ||, if 아래에서 부르지 않는다.
  #
  # The two-tier refusal `rundir_init` uses everywhere: a ledger → one `blocked`
  # row, a report line and the stop; no ledger → the stop alone. A row that
  # could not be written still leaves the stop — `report_append` writes the same
  # file unguarded, so it runs only after the row landed, and guarded, or the
  # condition that refused the row ends the process under `set -e` before `die`.
  #
  # `관측` is bounded to 500 bytes, row-safe; `재개 명령` is never cut, because a
  # cut command is a wrong command. `접기` skips the row when an unresolved
  # run-scope block with the same `사유` is already open.
  local lp n=0
  lp=$(rundir_ledger)
  if [ -n "$lp" ]; then
    LEDGER="$lp"
    if [ "${5:-}" = "접기" ]; then
      n=$( { cc_unresolved_blocked "$LEDGER" | cut -f2- | grep -cxF -- "$1" || true; } )
    fi
    if [ "${n:-0}" = "0" ]; then
      if ( rundir_row 'blocked' "대상=$RUN_ID" "스코프=run" "원인=막힘" "사유=$1" \
             "관측=$(run_row_safe "$2" 500)" "재개 명령=$3" ) 2>/dev/null; then
        ( report_append "보류" "$RUN_ID — [run/막힘] $1 — $2" ) 2>/dev/null || :
        log "park: $RUN_ID (run/막힘 · $1)" || :
      else
        warn "거부 행을 원장에 쓰지 못했습니다 — 정지만 남깁니다: ${1}" || :
      fi
    else
      log "같은 사유의 미해소 run 스코프 막힘이 이미 있어 행을 더하지 않습니다: $1" || :
    fi
  fi
  # THE REFUSAL CARRIES THE RECOVERY COMMAND VERBATIM. Without it the person
  # reading in the morning knows a run is stuck and not what to do about it.
  # `(없음)` is `park`'s "no command", and then the stop line carries no tail.
  case "$3" in '(없음)') die "$4" ;; *) die "$4 회복: $3" ;; esac
}

rundir_inventory_can_check() {
  # 0 when this entry can run the inventory check at all. The probe goes through
  # the path the checker really takes — the whole `route__jq_lib` compiled and
  # the regex builtin `test()` — because a `jq` that is present and does not run
  # would read a valid inventory as broken. The HOME shape matters because the
  # checker builds its `config_dir` prefix from it.
  if ! jq -n "$(route__jq_lib)"' "a" | test("a")' >/dev/null 2>&1; then
    RUN_INVENTORY_WHY=no-jq
    return 1
  fi
  case "${HOME:-}" in
    /) RUN_INVENTORY_WHY=home-shape; return 1 ;;
    /*/) RUN_INVENTORY_WHY=home-shape; return 1 ;;
    /*) ;;
    *) RUN_INVENTORY_WHY=home-shape; return 1 ;;
  esac
  return 0
}

rundir_inventory_root() {
  # The config root this entry names and the live inventory under it. 3 with
  # WHY=path when the root is not absolute, judged on the ORIGINAL value: an
  # empty HOME with `/.config` appended would pass an absoluteness check.
  local src val
  if [ -n "${XDG_CONFIG_HOME:-}" ]; then
    src=XDG_CONFIG_HOME; val="$XDG_CONFIG_HOME"
  else
    src=HOME; val="${HOME:-}"
  fi
  case "$val" in
    /*) ;;
    *) RUN_INVENTORY_WHY=path; RUN_INVENTORY_AT="${src}=「${val}」"; return 3 ;;
  esac
  if [ "$src" = "HOME" ]; then
    RUN_INVENTORY_ROOT="$val/.config"
  else
    RUN_INVENTORY_ROOT="$val"
  fi
  RUN_INVENTORY_ROOT_SRC="$src"
  RUN_INVENTORY_ROOT_VAL="$val"
  RUN_INVENTORY_LIVE="$RUN_INVENTORY_ROOT/cc-lane/accounts.json"
  return 0
}

rundir_inventory_absent() {
  # rundir_inventory_absent <live> — 0 only on a POSITIVE absence, 2 when the
  # live file is there, 1 (WHY, AT) when absence cannot be told.
  #
  # `[ -e ]` and the checker both read a file under an unsearchable directory, a
  # dangling ancestor and a dangling leaf as absent — and pinning any of those as
  # "no inventory" is the back door the base design refused: a broken inventory
  # read as none. So the walk climbs to the nearest ancestor that exists and
  # reads absence only from a searchable directory or from an ancestor that is
  # not a directory at all (ENOTDIR).
  local live="$1" d
  if [ -e "$live" ]; then return 2; fi
  if [ -L "$live" ]; then
    RUN_INVENTORY_WHY=dangling-link; RUN_INVENTORY_AT="$live"
    return 1
  fi
  d="$live"
  while :; do
    d="${d%/*}"
    [ -n "$d" ] || d="/"
    if [ -L "$d" ] && [ ! -e "$d" ]; then
      # dangling, or a cycle — `-e` follows it and fails either way
      RUN_INVENTORY_WHY=dangling-link; RUN_INVENTORY_AT="$d"
      return 1
    fi
    if [ -e "$d" ]; then
      if [ -d "$d" ] && [ ! -x "$d" ]; then
        RUN_INVENTORY_WHY=unsearchable-dir; RUN_INVENTORY_AT="$d"
        return 1
      fi
      return 0
    fi
    if [ "$d" = "/" ]; then return 0; fi
  done
}

rundir_inventory_judge() {
  # rundir_inventory_judge <inv> — what is at the baseline name now.
  #   0 usable / 1 unusable (WHY) / 2 empty / 3 cannot check (WHY)
  # WHY and AT are cleared on entry; PUB is not — the take clears its own.
  local inv="$1" t enc rc err
  RUN_INVENTORY_WHY=""
  RUN_INVENTORY_AT=""
  if [ -L "$inv" ]; then
    # Only a link whose target begins with the marker constant and a `/` is the
    # marker. `[ -L ] && [ ! -e ]` would accept anybody's dangling link.
    if ! t=$(readlink "$inv" 2>/dev/null); then
      RUN_INVENTORY_WHY=symlink
      return 1
    fi
    case "$t" in
      "$RUN_INVENTORY_ABSENT_MARK"/*) ;;
      *) RUN_INVENTORY_WHY=symlink; return 1 ;;
    esac
    enc=${t#"$RUN_INVENTORY_ABSENT_MARK"}
    # An entry that cannot name a root has no evidence about any root, and the
    # take in that shape is a CHECK, so that environment cannot have published
    # the marker either.
    if ! rundir_inventory_root; then
      RUN_INVENTORY_WHY=""
      RUN_INVENTORY_AT=""
      return 0
    fi
    if [ "$enc" = "$RUN_INVENTORY_ROOT" ]; then return 0; fi
    # One directory under another spelling — `/tmp` and `/private/tmp`, a
    # trailing slash, a `~/.config` that is a symlink — is the same root.
    if [ -d "$RUN_INVENTORY_ROOT" ] && [ "$enc" -ef "$RUN_INVENTORY_ROOT" ]; then return 0; fi
    rc=0
    rundir_inventory_absent "$RUN_INVENTORY_LIVE" || rc=$?
    if [ "$rc" = "0" ]; then return 0; fi
    # Another root whose inventory is there, or whose presence cannot be told.
    RUN_INVENTORY_WHY=absent-root
    RUN_INVENTORY_AT="$enc"
    return 1
  fi
  if [ ! -e "$inv" ]; then return 2; fi
  # The shape before anything is opened — a FIFO would block the check forever.
  if [ ! -f "$inv" ]; then RUN_INVENTORY_WHY=not-regular; return 1; fi
  if [ ! -r "$inv" ]; then RUN_INVENTORY_WHY=unreadable; return 1; fi
  if ! rundir_inventory_can_check; then return 3; fi
  rc=0
  err=$(route_inventory_check "$inv" 2>&1 >/dev/null) || rc=$?
  case "$rc" in
    0) return 0 ;;
    2) return 2 ;;
  esac
  RUN_INVENTORY_WHY=$(printf '%s\n' "$err" | sed -n 's/.*(\([^()]*\))$/\1/p' | tail -1)
  [ -n "$RUN_INVENTORY_WHY" ] || RUN_INVENTORY_WHY=parse
  return 1
}

rundir_inventory_take() {
  # rundir_inventory_take <inv> — publish a baseline at an empty name.
  #   0 a publish was attempted / 1 the live side refused (WHY, AT) /
  #   3 cannot check or place (WHY, AT) / 4 staging failed (WHY)
  # PUB is set only when this entry's own publish primitive returned 0:
  # `<형태><TAB><지문><TAB><대조값>`.
  #
  # The live file itself is never linked or renamed. A copy is staged into a
  # fresh `mktemp` inode, the staged bytes are checked, and exactly those bytes
  # are published. `link` and `ln -sn` both refuse a name that is already
  # taken, so racing entries leave one form at the name; which one won does not
  # decide any exit — the judge after the take does — only who writes the row.
  # There is no `ln -n` fallback for a host without `link`: it would reopen the
  # stray hard link inside a planted directory.
  local inv="$1" live arc target n chk tmp rc err fp
  RUN_INVENTORY_PUB=""
  rundir_inventory_root || return 3
  live="$RUN_INVENTORY_LIVE"
  arc=0
  rundir_inventory_absent "$live" || arc=$?
  if [ "$arc" = "1" ]; then return 1; fi
  if [ "$arc" = "0" ]; then
    target="$RUN_INVENTORY_ABSENT_MARK$RUN_INVENTORY_ROOT"
    # BYTES, BY `wc -c`: `${#}` counts characters, and a symlink target is
    # capped at 1023 bytes on macOS.
    n=$(printf '%s' "$target" | wc -c | tr -d ' ')
    if [ "$n" -gt 1023 ]; then
      RUN_INVENTORY_WHY=marker-length; RUN_INVENTORY_AT="$n"
      return 3
    fi
    if ln -sn "$target" "$inv" 2>/dev/null; then
      chk=$( { printf '%s' "$target" | shasum -a 256 | cut -d' ' -f1; } 2>/dev/null ) || chk=""
      RUN_INVENTORY_PUB="부재	-	${chk}"
    fi
    return 0
  fi
  if [ ! -f "$live" ]; then
    RUN_INVENTORY_WHY=not-regular; RUN_INVENTORY_AT="$live"
    return 1
  fi
  if [ ! -r "$live" ]; then
    RUN_INVENTORY_WHY=unreadable; RUN_INVENTORY_AT="$live"
    return 1
  fi
  if ! rundir_inventory_can_check; then
    RUN_INVENTORY_AT="$live"
    return 3
  fi
  if ! tmp=$(mktemp "$inv.tmp.XXXXXX" 2>/dev/null); then
    RUN_INVENTORY_WHY=tmp
    return 4
  fi
  if ! cat -- "$live" > "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || :
    RUN_INVENTORY_WHY=copy
    return 4
  fi
  rc=0
  err=$(route_inventory_check "$tmp" 2>&1 >/dev/null) || rc=$?
  if [ "$rc" != "0" ]; then
    rm -f "$tmp" 2>/dev/null || :
    if [ "$rc" = "2" ]; then
      RUN_INVENTORY_WHY=parse
    else
      RUN_INVENTORY_WHY=$(printf '%s\n' "$err" | sed -n 's/.*(\([^()]*\))$/\1/p' | tail -1)
      [ -n "$RUN_INVENTORY_WHY" ] || RUN_INVENTORY_WHY=parse
    fi
    RUN_INVENTORY_AT="$live"
    return 1
  fi
  if link "$tmp" "$inv" 2>/dev/null; then
    # Fingerprinted AFTER the publish and BEFORE the staged name goes, from the
    # staged bytes. A failing `shasum` leaves `cut` printing nothing, hence `-`.
    fp=$( { shasum -a 256 < "$tmp" | cut -d' ' -f1; } 2>/dev/null ) || fp=""
    [ -n "$fp" ] || fp=-
    RUN_INVENTORY_PUB="사본	${fp}	${fp}"
  fi
  rm -f "$tmp" 2>/dev/null || :
  return 0
}

rundir_inventory_last_fp() {
  # rundir_inventory_last_fp <원장> — `지문` of the ledger's last
  # `인벤토리 기준선` row, or nothing.
  { grep -E '^- `인벤토리 기준선` ' "$1" 2>/dev/null || true; } | tail -1 \
    | tr '|' '\n' | sed -n 's/^ *지문=//p' | sed 's/[[:space:]]*$//'
}

rundir_inventory_record() {
  # rundir_inventory_record <inv> <pub> <판정 루트> — the trace of a publish that
  # this entry won and the judge after it accepted: one `인벤토리 기준선` row.
  # With no ledger, or a row that did not land, the values go to
  # `inventory.unrecorded` and a later entry writes the row. Always 0 — failing
  # to leave the trace does not turn a healthy entry into a stop.
  #
  # `판정 루트` is carried rather than re-derived, because the entry that drains
  # the marker may run under another environment; it is the last field, so a tab
  # inside it cannot shift the others.
  local inv="$1" lp pfp form fp chk rest root="$3" um tmp
  form=${2%%	*}; rest=${2#*	}; fp=${rest%%	*}; chk=${rest#*	}
  um="$RUN_DIR/inventory.unrecorded"
  # An earlier baseline's unrecorded marker is stale once this publish exists.
  rm -f "$um" 2>/dev/null || :
  lp=$(rundir_ledger)
  if [ -n "$lp" ]; then
    pfp=$(rundir_inventory_last_fp "$lp")
    if ( LEDGER="$lp"; rundir_row '인벤토리 기준선' "형태=${form}" "지문=${fp}" \
           "판정 루트=${root}" "이전 지문=${pfp:--}" ) 2>/dev/null; then
      return 0
    fi
    warn "인벤토리 기준선 행을 원장에 쓰지 못했습니다 — 다음 진입이 미기록 표지에서 다시 씁니다: ${inv}" || :
  fi
  tmp="$RUN_DIR/inventory.unrecorded.tmp.$$"
  if printf '%s\t%s\t%s\t%s\n' "$form" "$fp" "$chk" "$root" > "$tmp" 2>/dev/null \
      && mv -f "$tmp" "$um" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || :
  warn "인벤토리 기준선의 미기록 표지를 쓰지 못했습니다 — 이 게시는 원장에 흔적을 남기지 못합니다: ${inv}" || :
  return 0
}

rundir_inventory_drain() {
  # rundir_inventory_drain <inv> — write the row a published baseline is still
  # missing. The claim is a rename, so two draining entries cannot both write;
  # the name is fingerprinted again, and a mismatch means a newer publish owns
  # the trace, so the claim is dropped. A row that fails puts the claim back —
  # unless a newer marker appeared meanwhile, which `mv -n` refuses. The usual
  # cost per entry is the one `[ -e ]`.
  local inv="$1" um="$RUN_DIR/inventory.unrecorded" claim lp rec rest form fp chk root now="" t pfp
  [ -e "$um" ] || return 0
  lp=$(rundir_ledger); [ -n "$lp" ] || return 0
  claim="$um.claim.$$"
  mv "$um" "$claim" 2>/dev/null || return 0          # 이름 바꾸기에서 진 쪽은 건너뛴다
  rec=$(sed -n '1p' "$claim" 2>/dev/null) || rec=""
  form=${rec%%	*}; rest=${rec#*	}; fp=${rest%%	*}; rest=${rest#*	}; chk=${rest%%	*}; root=${rest#*	}
  if [ -L "$inv" ]; then
    if t=$(readlink "$inv" 2>/dev/null); then
      now=$( { printf '%s' "$t" | shasum -a 256 | cut -d' ' -f1; } 2>/dev/null ) || now=""
    fi
  elif [ -f "$inv" ]; then
    now=$( { shasum -a 256 < "$inv" | cut -d' ' -f1; } 2>/dev/null ) || now=""
  fi
  if [ -z "$now" ] || [ "$now" != "$chk" ]; then rm -f "$claim" 2>/dev/null || :; return 0; fi
  pfp=$(rundir_inventory_last_fp "$lp")
  if ( LEDGER="$lp"; rundir_row '인벤토리 기준선' "형태=${form}" "지문=${fp}" \
         "판정 루트=${root}" "이전 지문=${pfp:--}" ) 2>/dev/null; then
    rm -f "$claim" 2>/dev/null || :
  else
    mv -n "$claim" "$um" 2>/dev/null || :; rm -f "$claim" 2>/dev/null || :
  fi
  return 0
}

rundir_inventory_snapshot() {
  # The last step of `rundir_init`, on every entry: judge the name, take a
  # baseline only when it is empty, judge again, leave the trace. The judge
  # after the take decides every exit; the take's own result decides only who
  # writes the success row. There is no retry loop.
  #
  # Every refusal is a plain statement inside a `case` arm, and every value its
  # words use is built in that arm BEFORE `rundir_refuse` — the gate runs under
  # `set -u`, and one unset variable expanded while building the arguments would
  # die with no row, no report line and no stop line. For the same reason every
  # local starts empty. A `$var` right before a non-ASCII byte is braced: bash
  # 3.2 reads the `「` byte as part of an unbraced name.
  local inv="$RUN_DIR/inventory.json" rc=0 trc=0 twhy="" tat="" tpub="" troot="" \
    why="" at="" hint="" target="" detail="" enc="" base="" first="" sroot="" q="" qs="" \
    caller="" roottail=""
  rc=0; rundir_inventory_judge "$inv" || rc=$?
  if [ "$rc" = "0" ]; then
    rundir_inventory_drain "$inv"
    return 0
  fi
  if [ "$rc" = "2" ]; then
    trc=0; rundir_inventory_take "$inv" || trc=$?
    # Moved out at once: the judge clears WHY and AT on entry.
    twhy=$RUN_INVENTORY_WHY tat=$RUN_INVENTORY_AT tpub=$RUN_INVENTORY_PUB
    if [ -n "$tpub" ]; then
      troot=$(run_row_safe "${RUN_INVENTORY_ROOT_SRC}=「${RUN_INVENTORY_ROOT_VAL}」" "$RUN_FIELD_MAX")
    fi
    rc=0; rundir_inventory_judge "$inv" || rc=$?
    if [ "$rc" = "0" ]; then
      routing_guard_record "$inv"
      ci_layer_record "$inv"
      if [ -n "$tpub" ]; then
        rundir_inventory_record "$inv" "$tpub" "$troot"
      else
        rundir_inventory_drain "$inv"
      fi
      return 0
    fi
  fi
  # `RUN_DIR` has one formula, `<state root>/cc-cmds/run/<id>`, and an id holds
  # no `/`, so stripping the tail gives the state root back.
  sroot=${RUN_DIR%/cc-cmds/run/*}
  q=$(printf %q "$inv")
  qs=$(printf %q "$sroot")
  caller=${CC_PIPELINE_STAGE_ID:-리드}
  case "$rc" in
    1)
      why=$RUN_INVENTORY_WHY
      case "$why" in
        config_dir-prefix|absent-root)
          roottail="기준선을 뜬 루트가 이 런이 쓸 루트였다면 이름을 지우지 말고 XDG_STATE_HOME=${qs} 를 둔 채 그 루트로 다시 진입하십시오 — 상태 루트가 같아야 같은 런 디렉터리에 닿습니다. 그 루트가 이 런이 쓸 루트가 아니었다면 그 루트로 진입하는 스폰 경로를 먼저 멈추고, 이 이름을 지운 뒤(rm -rf ${q}) 이 런의 루트로 다시 진입하십시오 — 먼저 멈추지 않으면 그 경로의 다음 진입이 틀린 기준선을 다시 뜹니다. 다시 뜬 기준선은 원장에 새 인벤토리 기준선 행을 남깁니다."
          if [ "$why" = "config_dir-prefix" ]; then
            first=$(jq -r '.accounts[0].config_dir // "-"' "$inv" 2>/dev/null) || first="-"
            rundir_refuse "인벤토리 기준선 루트 불일치" \
              "런 디렉터리의 인벤토리 스냅숏이 이 진입의 HOME 과 맞지 않습니다: inventory.json (config_dir-prefix; 이 진입의 HOME=「${HOME:-}」, 스냅숏의 첫 config_dir=「${first}」, 상태 루트=「${sroot}」, 호출자=${caller})" \
              "(없음)" \
              "런 디렉터리의 인벤토리 스냅숏이 이 진입의 HOME 과 맞지 않아 init 에서 멈춥니다: ${inv} (config_dir-prefix; 이 진입의 HOME=「${HOME:-}」, 스냅숏의 첫 config_dir=「${first}」, 상태 루트=「${sroot}」). ${roottail}" \
              접기
          else
            enc=$RUN_INVENTORY_AT
            base=$RUN_INVENTORY_ROOT
            rundir_refuse "인벤토리 기준선 루트 불일치" \
              "런 디렉터리의 부재 기준선은 다른 설정 루트에서 판정됐고 이 진입의 설정 루트에서는 인벤토리의 부재를 확정할 수 없습니다: inventory.json (absent-root; 기준선의 설정 루트=「${enc}」, 이 진입의 설정 루트=「${base}」, 상태 루트=「${sroot}」, 호출자=${caller})" \
              "(없음)" \
              "런 디렉터리의 부재 기준선은 다른 설정 루트에서 판정됐고 이 진입의 설정 루트에서는 인벤토리의 부재를 확정할 수 없어 init 에서 멈춥니다: ${inv} (absent-root; 기준선의 설정 루트=「${enc}」, 이 진입의 설정 루트=「${base}」, 상태 루트=「${sroot}」). ${roottail}" \
              접기
          fi ;;
        *)
          rundir_refuse "인벤토리 스냅숏 손상" \
            "런 디렉터리의 인벤토리 스냅숏을 기준선으로 받아들이지 못했습니다: inventory.json (${why}) — 스냅숏을 뜬 진입과 다른 사용자의 진입이면 지우지 마십시오" \
            "rm -rf ${q}" \
            "런 디렉터리의 인벤토리 스냅숏을 기준선으로 받아들이지 못해 init 에서 멈춥니다: ${inv} (${why}) — 부재로도 지금의 살아 있는 인벤토리로도 대신하지 않습니다. 이 진입의 사용자가 스냅숏을 뜬 진입과 다르면 지우지 말고 그 사용자로 다시 진입하십시오. 재발행하려면 이 이름을 지우십시오 — 다음 진입이 그 시점의 살아 있는 인벤토리로 기준선을 다시 뜨고, 인벤토리가 없으면 부재로 고정합니다." \
            접기 ;;
      esac ;;
    3)
      why=$RUN_INVENTORY_WHY
      target="$inv"
      case "$why" in
        no-jq) detail="jq 없음" ;;
        home-shape) detail="HOME=「${HOME:-}」" ;;
        *) detail="${why}" ;;
      esac
      rundir_refuse "인벤토리 검사 불가" \
        "이 진입은 인벤토리를 검사할 수 없습니다: ${target} (${why}: ${detail}; 호출자=${caller})" \
        "(없음)" \
        "이 진입은 인벤토리를 검사할 수 없어 init 에서 멈춥니다: ${target} (${why}: ${detail}) — 검사 없이 받아들이지도, 깨진 것으로 판정하지도, 부재로 고정하지도 않습니다. 이 진입의 환경을 고쳐 다시 진입하십시오." \
        접기 ;;
    *)
      case "$trc" in
        1)
          why=$twhy
          at=$tat
          if [ "$why" = "config_dir-prefix" ]; then hint="; 이 진입의 HOME=${HOME:-}"; fi
          rundir_refuse "살아 있는 인벤토리 손상" \
            "살아 있는 인벤토리로 이 런의 기준선을 뜰 수 없습니다: ${at} (${why})${hint}" \
            "cc-lane account check" \
            "살아 있는 인벤토리로 이 런의 기준선을 뜰 수 없어 init 에서 멈춥니다: ${at} (${why})${hint} — 깨졌거나 있는지 확인할 수 없는 인벤토리를 부재로 읽으면 이 런이 끝까지 한 좌석으로 고정되어 사람이 쓰려고 남겨 둔 계정 위에 무인 부하가 올라갈 수 있으므로 기준선을 쓰지 않습니다. 인벤토리를 고친 뒤 다시 진입하면 그때 기준선을 뜹니다." \
            접기 ;;
        3)
          why=$twhy
          case "$why" in
            path|marker-length) target="$inv" ;;
            *) target="$tat" ;;
          esac
          case "$why" in
            no-jq) detail="jq 없음" ;;
            home-shape) detail="HOME=「${HOME:-}」" ;;
            path) detail="${tat}" ;;
            marker-length) detail="표지 대상이 ${tat}바이트로 1023바이트를 넘습니다" ;;
            *) detail="${why}" ;;
          esac
          rundir_refuse "인벤토리 검사 불가" \
            "이 진입은 인벤토리를 검사할 수 없습니다: ${target} (${why}: ${detail}; 호출자=${caller})" \
            "(없음)" \
            "이 진입은 인벤토리를 검사할 수 없어 init 에서 멈춥니다: ${target} (${why}: ${detail}) — 검사 없이 받아들이지도, 깨진 것으로 판정하지도, 부재로 고정하지도 않습니다. 이 진입의 환경을 고쳐 다시 진입하십시오." \
            접기 ;;
        *)
          if [ "$trc" = "0" ]; then why=publish; else why=${twhy:-publish}; fi
          rundir_refuse "인벤토리 스냅숏 게시 실패" \
            "런 디렉터리에 인벤토리 스냅숏을 쓰지 못했습니다(${why}): inventory.json" \
            "(없음)" \
            "런 디렉터리에 인벤토리 스냅숏을 쓰지 못했습니다(${why}): ${inv} — 게시한 뒤에도 이름이 비어 있다면 회복 중의 rm 이 겹쳤거나, 런 디렉터리가 다시 만들어졌거나, 이 호스트에서 link 를 쓸 수 없거나 이 파일 시스템이 하드링크를 만들지 못한 것입니다. 앞의 둘이면 다시 진입할 때 기준선을 뜨고, 이유가 tmp·copy 이거나 link·하드링크를 쓸 수 없는 호스트라면 호스트(디스크 공간·권한·link·파일 시스템)를 고친 뒤 다시 진입해야 합니다." \
            접기 ;;
      esac ;;
  esac
}

# ---------------------------------------------------------------------------
# Account resolver seam. Today a trivial single-account resolver; the planned
# multi-account router drops in here. Every re-dispatch goes through it — which
# has to be explicit, because a limit hit that arrives as a CLEAN terminal
# envelope lands on the "dead + predicate false" row, and that row would
# otherwise throw the work straight back at the account that just ran out.
# ---------------------------------------------------------------------------
LANE_RECORD=""
lane_record_read() {
  # lane_record_read <파일> <출처 문면> <폴백의 해악> — 기록된 레인 한 줄을 읽어
  # `LANE_RECORD` 에 넣는다. 세 결과를 가른다:
  #
  #   0 — 읽었고 값이 있고 쓸 수 있다. `LANE_RECORD` 에 들어 있다.
  #   1 — 거부. 사유를 stderr 에 적었다. 호출자는 다음 단으로 내려가면 안 된다.
  #   2 — 기록이 진짜로 없다. 다음 단으로 내려가도 된다.
  #
  # 「읽을 수 없었다」와 「읽었더니 비어 있었다」를 가르는 것이 이 함수의 요점이다.
  # 이전 형태는 두 단이 각각 `v=$(sed -n 1p … 2>/dev/null)` 뒤에 `[ -n "$v" ]` 만
  # 보았고, 읽을 수 없는 파일은 `sed` 를 실패시키고 `2>/dev/null` 이 사유를 버리므로
  # `v` 가 비어 — 기록이 아예 없었던 것처럼 그 단을 건너뛰고 조용히 아래 단으로
  # 폴백했다. 그런데 읽을 수 없는 기록은 없는 것도 빈 것도 아니라 **존재하지만
  # 읽히지 않는** 기록이고, 바로 아래 주석이 금지한다고 적은 폴백에 경고 한 줄 없이
  # 착지한다. 실측: 내용이 유효한 레인 디렉터리인 파일을 `chmod 000` 한 뒤 두 단
  # 모두 rc=0 으로 기본 레인을 반환했고 stderr 에는 아무것도 나오지 않았다. 3단
  # 파일은 운영자가 쓰는 것이라 `sudo` 아래에서 만들어진 root 소유 사본이 평범한
  # 도달 경로이고, 그 뒤 모든 무인 런이 아무 데도 메시지를 남기지 않고 잘못된
  # 계정을 쓴다.
  #
  # 제어 문자도 여기서 거부한다. 이 값은 프로브의 네 필드 계약에서 **마지막
  # 필드**로 발행되므로, 탭 하나가 필드를 하나 늘리고 개행 하나가 레코드를 통째로
  # 만들어 낸다 — 스왑 스케줄러가 읽는 줄이다.
  #
  # 한 함수인 이유는 두 단이 **같은** 처리를 받아야 하기 때문이다. 나란한 두 블록은
  # 한쪽만 고쳐도 통과하고, 그때 아래 주석의 진술은 절반만 참인 채로 남는다.
  #
  # `[ -r ]` 검사와 첫 줄 읽기의 종료 상태 검사는 서로의 중복 커버다 — 어느 한쪽을
  # 지워도 거부는 그대로 나고 거부 사유 문면만 바뀐다. 둘 다 두는 이유는 두 실패가
  # 같은 것이 아니기 때문이다. 「열 수 없다」는 권한이고 「읽다 실패했다」는 그 밖의
  # 모든 것이며, 무인 런의 아침 감사에서 그 둘은 다른 행동을 부른다.
  # 첫 줄은 내장 `read` 로 읽는다. 개행 없이 끝나는 마지막 줄도 `read` 가 값을 채운 뒤
  # rc 1 을 내므로, 값이 있거나 파일이 비어 있으면 읽기 성공으로 본다. 그 밖의 rc 1 과
  # 리다이렉션 실패는 「읽기 실패」다. 종료 상태는 `rc=$?` 로 따로 받지 않고
  # `|| rc=$?` 로 받는다. 이 파일은 `set -e` 아래 돌므로 실패한 명령은 다음 줄이
  # 실행되기 전에 셸을 끝내고, 그러면 이 함수가 존재하는 이유인 「읽기 실패」 분기가
  # 도달 불가가 된다.
  local f="$1" src="$2" harm="$3" v rc
  LANE_RECORD=""
  [ -f "$f" ] || return 2
  if [ ! -r "$f" ]; then
    warn "$src 를 읽을 수 없습니다: $f — 기록이 없는 것이 아니라 읽히지 않는 것이므로 폴백하지 않고 정지합니다(폴백하면 $harm)"
    return 1
  fi
  rc=0
  v=''
  { IFS= read -r v || [ -n "$v" ] || [ ! -s "$f" ]; } 2>/dev/null < "$f" || rc=$?
  if [ "$rc" != "0" ]; then
    warn "$src 를 읽는 중 실패했습니다(rc=$rc): $f — 폴백하지 않고 정지합니다(폴백하면 $harm)"
    return 1
  fi
  [ -n "$v" ] || return 2
  case "$v" in
    *[[:cntrl:]]*)
      warn "$src 에 제어 문자가 들어 있습니다: $f — 폴백하지 않고 정지합니다(폴백하면 $harm, 그리고 이 값은 프로브의 한 줄 계약에서 마지막 필드로 발행됩니다)"
      return 1 ;;
  esac
  if [ ! -d "$v" ]; then
    warn "$src 가 디렉터리가 아닙니다: $v ($f) — 폴백하지 않고 정지합니다(폴백하면 $harm)"
    return 1
  fi
  LANE_RECORD="$v"
  return 0
}

write_run_record() {
  # write_run_record <경로> <값> — 같은 디렉터리의 임시 파일에 쓰고 `mv` 로 제자리에
  # 옮긴다. 리다이렉션은 `printf` 가 돌기 **전에** 파일을 만들고 잘라 내므로, 그
  # 순간 죽은 드라이버(또는 ENOSPC)는 0바이트 기록을 남긴다 — `lane-probe.sh` 가 pid
  # 파일에 대해 논증하는 바로 그 만들고-쓰기 위험이다. 그리고 0바이트 레인 기록은
  # 특히 나쁘다: 리졸버가 그것을 「없음」으로 읽고 폴백하므로 이후 모든 디스패치가
  # 환경과 머신 설정에서 레인을 다시 결정하는데, 그것이 정확히 2단을 둔 이유의
  # 정반대다. 이 형태에서는 기록이 「없거나 완전」 두 상태만 갖는다.
  local dst="$1" val="$2" tmp="$1.tmp.$$"
  printf '%s\n' "$val" > "$tmp" || { rm -f "$tmp" 2>/dev/null; return 1; }
  mv -f "$tmp" "$dst" || { rm -f "$tmp" 2>/dev/null; return 1; }
  return 0
}

resolve_account_seat_reverted() {
  # True inside the process tree of a shift the gate moved to another account:
  # the actor is a shift (`CC_PIPELINE_SHIFT_ID` is set), the gate exported
  # `CC_GATE_SHIFT_LANE`, and that value is the current `CLAUDE_CONFIG_DIR`,
  # compared with any trailing slash dropped. Every launch that is not such a
  # move exports `CC_GATE_SHIFT_LANE` empty, so a seat-lane shift and a stage
  # never take this branch.
  [ -n "${CC_PIPELINE_SHIFT_ID:-}" ] || return 1
  [ -n "${CC_GATE_SHIFT_LANE:-}" ] || return 1
  [ -n "${CLAUDE_CONFIG_DIR:-}" ] || return 1
  local a="${CC_GATE_SHIFT_LANE%/}" b="${CLAUDE_CONFIG_DIR%/}"
  [ "$a" = "$b" ]
}

resolve_account() {
  # FOUR TIERS, in order: the environment, this run's own record, the machine's
  # setting for the operator, the built-in default. Tier 1's return value is
  # byte-identical to what the single-tier form produced, which is what keeps a
  # run that sets the variable unchanged by this widening.
  #
  # TIER 1 IS NOT VALIDATED AND THAT IS DELIBERATE. The acceptance criterion for
  # this widening is that a run setting the variable gets back exactly what the
  # single-tier form gave it, byte for byte; a check here would change that
  # return value. So a control character reaching through the environment is a
  # stated residue rather than a closed hole — it touches the probe's
  # `--resolve` single-field output and cannot manufacture a four-field record,
  # and the probe's own field printer refuses it there.
  #
  # TIER 2 IS WHY A RUN'S DEFAULT SEAT DOES NOT MOVE WHILE IT RUNS. This
  # resolver is called on every stage DISPATCH and not once per run, so with
  # only the environment and the machine setting, two dispatches of one run
  # could resolve differently — the setting file is editable while the run is
  # going, and the environment is not inherited identically by every spawn
  # path. `rundir_init` writes the answer once and every dispatch after it
  # reads that file.
  #
  # WHAT IT PINS IS THE SEAT, NOT EVERY STAGE'S LANE. Wherever routing is off
  # for this run — the router dormant, or the run's inventory baseline saying
  # there is no inventory — every stage lands on the seat, so a fixed seat is
  # what keeps the run on one lane. With routing on, the router places stages
  # on inventory accounts and stages of one run on different lanes are the
  # design; what this tier still forbids is the seat itself moving mid-run.
  #
  # TIERS 2 AND 3 DO NOT FALL THROUGH ON A BAD VALUE. A recorded path that is
  # not a directory is a BROKEN record, not an absent one; falling back would
  # spend the opposite lane's quota under a run somebody deliberately sent
  # elsewhere, and it would do it silently. Absent or empty genuinely is absent
  # and falls through to the next tier.
  #
  # AND "ABSENT" IS DECIDED BY WHETHER THE FILE COULD BE READ, NOT BY WHAT `sed`
  # HAPPENED TO PRINT. An unreadable record is neither absent nor empty, and the
  # old form folded it into "empty" and fell through anyway. `lane_record_read`
  # above returns three values so that this distinction has somewhere to live,
  # and both tiers call the same function so it cannot be half-fixed.
  #
  # THE REFUSAL IS A NON-ZERO RETURN WITH THE REASON ON STDERR, NEVER `die`.
  # Every call site is a command substitution, so an `exit` here would kill only
  # the subshell and hand the caller an empty string — which concatenates into
  # `/projects` and reads as an ordinary miss. The callers below turn the
  # non-zero into the stop.
  #
  # A SHIFT MOVED OFF THE SEAT LANE SKIPS TIER 1. The gate launches such a
  # shift with `CLAUDE_CONFIG_DIR` and `CC_GATE_SHIFT_LANE` both set to the
  # chosen account's directory; inside it, tier 1 would answer that account
  # as the run's seat, and every stage that falls back to the seat would land
  # on it, outside the router's lease ledger. `resolve_account_seat_reverted`
  # is evaluated on every call against the environment as it is then, so a
  # routed stage launch that rebinds `CLAUDE_CONFIG_DIR` function-locally
  # breaks the match and gets tier 1 back for that span.
  local f rc
  if [ -n "${CLAUDE_CONFIG_DIR:-}" ] && ! resolve_account_seat_reverted; then
    printf '%s' "$CLAUDE_CONFIG_DIR"
    return 0
  fi

  if [ -n "${RUN_DIR:-}" ]; then
    rc=0
    lane_record_read "$RUN_DIR/config-dir" "런 디렉터리의 config-dir" \
      "한 런의 기본 좌석이 디스패치마다 다시 정해져 다른 레인으로 바뀔 수 있습니다" || rc=$?
    if [ "$rc" = "1" ]; then return 1; fi
    if [ "$rc" = "0" ]; then
      printf '%s' "$LANE_RECORD"
      return 0
    fi
  fi

  f="${XDG_CONFIG_HOME:-$HOME/.config}/cc-cmds/config-dir"
  rc=0
  lane_record_read "$f" "설정 파일의 config-dir" \
    "운영자가 의도적으로 보낸 런이 조용히 반대 레인의 할당량을 씁니다" || rc=$?
  if [ "$rc" = "1" ]; then return 1; fi
  if [ "$rc" = "0" ]; then
    printf '%s' "$LANE_RECORD"
    return 0
  fi

  printf '%s' "$HOME/.claude"
}

# ---------------------------------------------------------------------------
# Headroom, read from the pacing sensor and never computed here.
#
# `fleet.sh sensor` publishes `pace/state.json` once a minute with one entry
# per seat: the allowance the tracker grants that seat (`allow`, %p/h), how far
# into its five-hour session window it is (`session_pct`), and — at the top —
# the burn one stage costs over the four-hour window (`burn_per_stage_4h`).
# This reader joins the seat this run dispatches on to that entry and answers
# ONE question: is there room for one more stage on this seat right now.
#
# THE SEAT IS RE-RESOLVED ON EVERY CALL, for the same reason `resolve_account`
# itself is called per dispatch and not per run: the setting file is editable
# while the run is going, and an answer cached at run start would be about a
# seat the run may no longer be on.
#
# UNKNOWN IS "NO HEADROOM". A state that is absent, unreadable, on another
# schema, older than three sensor periods, or missing this seat answers 1 — the
# same value the trivial resolver this replaces always returned, so a machine
# without the sensor keeps the behaviour it had. The threshold is the sensor's
# own (`FLEET_STATE_STALE_SECONDS`), and `scripts/lint-pace-threshold-pins.sh`
# refuses the two drifting apart.
#
# WHAT THIS DOES NOT CHANGE. The `kill_permitted` conjunction at the call site
# and the set of stages the reap path may take are untouched: this function only
# widens the branch that used to be unreachable, and it does so only when the
# sensor has positively said there is room.
# ---------------------------------------------------------------------------
readonly RUN_PACE_STALE_SECONDS=180
readonly RUN_PACE_SCHEMA='cc-pace-state v1'
readonly RUN_PACE_SESSION_WINDOW_PCT_MAX=80

run_pace_root() {
  printf '%s' "${RUN_PACE_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace}"
}

account_has_headroom() {
  local home f now verdict
  home=$(resolve_account 2>/dev/null) || return 1
  [ -n "$home" ] || return 1
  f="$(run_pace_root)/state.json"
  [ -r "$f" ] || return 1
  now=$(date -u +%s)
  verdict=$(jq -r \
    --arg schema "$RUN_PACE_SCHEMA" --arg home "$home" \
    --argjson now "$now" --argjson stale "$RUN_PACE_STALE_SECONDS" \
    --argjson pctmax "$RUN_PACE_SESSION_WINDOW_PCT_MAX" '
    if .schema != $schema then "unknown"
    elif (($now - (.computed_at_epoch // 0)) > $stale) then "unknown"
    else
      (.burn_per_stage_4h) as $need
      | ([.seats[]? | select(.home == $home)] | first) as $seat
      | if ($seat == null) or ($seat.allow == null) or ($seat.session_pct == null) or ($need == null) then "unknown"
        elif ($seat.allow >= $need) and ($seat.session_pct < $pctmax) then "room"
        else "full" end
    end' "$f" 2>/dev/null) || return 1
  [ "$verdict" = "room" ]
}

# ---------------------------------------------------------------------------
# The driver's half of account routing: what `stage_spawn` asks the router, the
# lease a grant leaves behind, and when that lease goes back.
#
# EVERY LEASE CALL IS `|| rc=$?`. A bare call under `set -e` turns a lock
# timeout or a refused holder into the driver's death, and a lease is never
# worth the run.
#
# THE LEASE TABLE IS `run_pace_root`'s, always — the same root the router
# reads, so a fixture that isolates the pace root isolates the leases with it.
# ---------------------------------------------------------------------------

# A launch the router did not grant, or the guard record refused. 127 and 78
# already belong to `stage_spawn` (no CLI, no settings), and a caller reads
# either of those as a failure of the launch itself; this one says the launch
# was declined and why, in STAGE_SPAWN_PARK_REASON, and the caller parks that
# stage alone rather than reading a crash and retrying into the same answer.
readonly STAGE_SPAWN_PARK_RC=79

spawn_route_request() {
  # spawn_route_request <lineage> <event> <kind> <bound account or empty> — the
  # router request for one launch. The holder is this driver: `$$` inside a
  # command substitution is still the parent's pid, which is the point.
  jq -cn --arg run "$RUN_ID" --arg lin "$1" --arg ev "$2" --arg kind "$3" --arg bound "${4:-}" \
    --argjson pid "$$" --argjson dl "$(wait_request_deadline "$3")" \
    --argjson pinf "$(kind_pin_request_json "$3")" \
    '{run_id: $run, lineage: $lin, event: $ev, kind: $kind, holders: [$pid],
      bound_account: (if $bound == "" then null else $bound end)}
     + (if $dl == null then {} else {deadline: $dl} end)
     + $pinf'
}

spawn_wait_key() {
  # spawn_wait_key <dispatch id> — the key a driver wait's marker is named by:
  # the segment for a segment dispatch, the step id for a run-scope one. The
  # readers of `<key>.waiting` match on that, as they do for the gate's waits.
  local seg
  seg=$(spawn_did_segment "$1")
  if [ "$seg" = "-" ]; then printf '%s' "${1%.retry}"; else printf '%s' "$seg"; fi
}

spawn_rerun_line() {
  # The command a person runs to pick this run up again after a park.
  if [ -n "${MANIFEST:-}" ]; then
    printf 'run.sh --manifest %s --run-id %s' "$MANIFEST" "$RUN_ID"
  else
    printf 'run.sh 를 같은 인자와 --run-id %s 로 다시 시작' "$RUN_ID"
  fi
}

spawn_park_recmd() {
  # spawn_park_recmd <recovery> <ready-at iso> — the resume command a router
  # park carries: what the router said to do, when, and how to start again.
  printf '%s — ready_at=%s — %s' "${1:-(라우터 회복 없음)}" "${2:--}" "$(spawn_rerun_line)"
}

# The driver's four callbacks for `stage_wait_loop`, reading the wait they
# belong to from SPAWN_WAIT_* globals `spawn_route_wait` sets.
spawn_wait_heartbeat() {
  run_gate_call gate_stage_wait_row "$SPAWN_WAIT_DID" "$1" "$SPAWN_WAIT_BIND"
}

spawn_wait_deadline() {
  # <ready-at iso> <basis> <recovery> — the one deadline park row of this
  # wait. The caller's router-park helper sees STAGE_SPAWN_ALREADY_PARKED and
  # writes nothing more.
  park "$SPAWN_WAIT_TARGET" cone 막힘 "마감 초과 — $SPAWN_WAIT_KEY" "$(now_iso) ready_at=$1" \
    "$(spawn_park_recmd "$3" "$1")" "$SPAWN_WAIT_KEY" "$2"
  STAGE_SPAWN_ALREADY_PARKED=1
}

spawn_wait_stop() {
  # Any other stop is parked by the caller at its own scope; this only names it.
  STAGE_SPAWN_PARK_REASON="$1"
}

spawn_wait_ended() {
  # Fails once a boundary has ended the run, read by the gate's own run-end
  # refusal. Only that refusal's code counts as an end: a gate that could not
  # be sourced is not evidence that the run is over.
  local rc=0
  run_gate_call gate_run_ended_ok skill - 2>/dev/null || rc=$?
  [ "$rc" != "3" ]
}

spawn_route_wait() {
  # spawn_route_wait <dispatch id> <kind> <event> <bound account> <WAIT envelope>
  # — wait for a grant in this process. 0 with the grant in WAIT_LOOP_ENV; 1
  # with the reason in STAGE_SPAWN_PARK_REASON otherwise (and, for a deadline
  # park, the row already written and STAGE_SPAWN_ALREADY_PARKED set).
  #
  # THE FIRST `stage-wait` ROW IS WRITTEN BEFORE THE LOOP, synchronously. The
  # loop's first row comes a chunk later, and until then the previous stage's
  # `stage-result` would stay the ledger's last row — the shape the watcher's
  # after-stage arm reads as a router that stopped acting.
  #
  # THE HOLDER IS THIS SHELL'S OWN PID. `$$` names the top-level driver even in
  # a subshell, and a subshell that waits must be the one a reader checks.
  local did="$1" kind="$2" ev="$3" bound="$4" env="$5" key m holder grp upto urg rec wnonce="-" rrc=0 lrc=0 wrc=0
  STAGE_SPAWN_PARK_REASON=$(wait_router_why "$env")
  if ! cc_effective_stall "$RUN_DIR" >/dev/null; then
    STAGE_SPAWN_PARK_REASON="$STAGE_SPAWN_PARK_REASON (실효 정지 임계를 읽지 못해 기다리지 않는다)"
    return 1
  fi
  run_gate_call gate_stage_wait_row "$did" "$env" "$bound" || lrc=$?
  if [ "$lrc" != "0" ]; then
    STAGE_SPAWN_PARK_REASON="$STAGE_SPAWN_PARK_REASON (stage-wait 행 기록 거부 rc=$lrc)"
    return 1
  fi
  key=$(spawn_wait_key "$did")
  m="$RUN_DIR/$key.waiting"
  holder=$(exec sh -c 'echo $PPID')
  grp=$(printf '%s' "$env" | jq -r '.group // "-"' 2>/dev/null || printf '%s' '-')
  upto=$(printf '%s' "$env" | jq -r '.until_epoch | if type == "number" then floor | tostring else "-" end' 2>/dev/null || printf '%s' '-')
  # The entry is marked urgent only from the envelope's `urgent`; the shell does
  # not read the lane pin again — the router already left `urgent` off a pinned
  # request.
  urg=$(printf '%s' "$env" | jq -r 'if .urgent == true then "1" else "" end' 2>/dev/null || printf '')
  if [ "$grp" != "-" ]; then
    rec=$(route_lease_wait_put --table "$(run_pace_root)/leases" --now "$(now_epoch)" --run-id "$RUN_ID" \
            --lineage "$SPAWN_LINEAGE" --group "$grp" --inventory "$RUN_DIR/inventory.json" \
            --holder "$holder" ${kind:+--kind "$kind"} ${urg:+--urgent 1} 2>/dev/null) || rrc=$?
    if [ "$rrc" = "0" ]; then
      wnonce=$(printf '%s' "$rec" | jq -r '.nonce // "-"' 2>/dev/null || printf '%s' '-')
    else
      log "대기 항목을 FIFO 에 넣지 못했습니다 rc=$rrc — $did ($SPAWN_LINEAGE)"
    fi
  fi
  if ! wait_marker_write "$m" "보유자=$holder" "지문=$(cc_proc_fingerprint "$holder")" "기록자=드라이버" \
         "계보=$SPAWN_LINEAGE" "그룹=$grp" "까지=$upto" "갱신=$(now_epoch)" "종류=$kind" "논스=$wnonce" \
         "$(wait_seen_kv "$env")"; then
    [ "$wnonce" = "-" ] || route_lease_wait_drop "$(run_pace_root)/leases" "$RUN_ID" "$SPAWN_LINEAGE" "$wnonce" >/dev/null 2>&1 || true
    STAGE_SPAWN_PARK_REASON="$STAGE_SPAWN_PARK_REASON (대기 표지를 쓰지 못했다)"
    return 1
  fi
  log "$did: 계정 대기 — 그룹 $grp, 까지 $(wait_epoch_iso "$upto")"
  SPAWN_WAIT_DID=$did; SPAWN_WAIT_BIND=$bound; SPAWN_WAIT_KEY=$key
  SPAWN_WAIT_TARGET=${CC_SPAWN_PARK_TARGET:-$key}
  stage_wait_loop "$key" "$kind" "$m" "$ev" "$bound" \
    spawn_wait_heartbeat spawn_wait_deadline spawn_wait_stop spawn_wait_ended || wrc=$?
  [ "$wrc" = "0" ] || return 1
  # The launch follows at once in this same process, so the marker goes now: a
  # refusal between here and the spawn would otherwise leave a live holder
  # marking a key nothing is waiting on.
  wait_drop "$m"
  return 0
}

spawn_drop_dead_waiters() {
  # The driver's own markers whose holder is gone — a driver that died while
  # waiting. Its attempt counter reads `stage-result` rows, so nothing else
  # needs settling.
  local f pid fp
  for f in "$RUN_DIR"/*.waiting; do
    [ -f "$f" ] || continue
    [ "$(cc_waiting_field "$f" '기록자')" = "드라이버" ] || continue
    pid=$(cc_waiting_field "$f" '보유자' | tr -d '[:space:]')
    fp=$(cc_waiting_field "$f" '지문')
    cc_holder_is_live "$pid" "$fp" && continue
    wait_drop "$f"
  done
  return 0
}

park_router() {
  # park_router <target> <anchor> <scope> [<reason>] — the one place the driver
  # parks on a launch it was refused. A deadline verdict is a cone on the
  # anchor, whatever the site's own scope; anything else keeps the site's scope.
  # Either way the row carries the router's recovery and the observed ready_at.
  # A wait loop that already wrote its deadline park leaves nothing to write.
  # Each scope is spelled at its own `park` call, as at every other park site.
  local target="$1" anchor="$2" scope="$3" reason="${4:-$STAGE_SPAWN_PARK_REASON}" recmd
  [ "${STAGE_SPAWN_ALREADY_PARKED:-0}" = "1" ] && return 0
  recmd=$(spawn_park_recmd "${STAGE_SPAWN_PARK_RECOVERY:-}" "${STAGE_SPAWN_PARK_UNTIL:-}")
  case "$reason:$scope" in
    "라우터 판정 PARK deadline"*)
      park "$target" cone 막힘 "마감 초과 — $anchor" "$reason" "$recmd" "$anchor" \
        "계보=${SPAWN_LINEAGE:--} 라우터 마감 판정 ready_at=${STAGE_SPAWN_PARK_UNTIL:--}" ;;
    *:act)  park "$target" act 막힘 "게이트 park" "$reason" "$recmd" ;;
    *:cone) park "$target" cone 막힘 "게이트 park" "$reason" "$recmd" ;;
    *:run)  park "$target" run 막힘 "게이트 park" "$reason" "$recmd" ;;
    *) die "라우터 파킹의 스코프를 지명하지 못했다: '$scope' (대상 $target)" ;;
  esac
}

spawn_did_segment() {
  # spawn_did_segment <dispatch id> — the `세그먼트` this dispatch's rows carry:
  # the second colon field of a segment dispatch (`S4:<seg>:<cycle>` and its
  # kin), `-` for a run-scope stage.
  case "$1" in
    *:*) printf '%s' "$1" | cut -d: -f2 ;;
    *) printf '%s' '-' ;;
  esac
}

run_gate_call() {
  # run_gate_call <function> [args...] — one gate function, run in a child shell
  # that sources the gate. The gate's row builders are defined once, there; a
  # driver row built from the same function and the same arguments is the same
  # bytes as the gate's. Sourced in a child for the reason `absorb_stage_judgment`
  # states: sourcing re-initializes this shell's run state.
  #
  # THE DOCUMENT CONTEXT CROSSES TOO. Sourcing resets `DOC` and its kin to
  # empty, and a gate function that reads the frozen document then sees none:
  # the `segment` arm stamps no `선언 다이제스트` on a landing and `apply_field`
  # falls back to the manifest alone. So the paths `derive_paths_from_manifest`
  # resolved in this shell are restored beside the run identity.
  local gate="$ORCH_DIR/gate.sh"
  [ -f "$gate" ] || { warn "게이트 파일이 없습니다 — $gate"; return 9; }
  CC_GATE_SOURCE_ONLY=1 bash -c '
    g=$1; mf=$2; rid=$3; rd=$4; led=$5; gr=$6
    cdoc=$7; ckey=$8; cdir=$9; cdb=${10}; cslug=${11}; cbase=${12}; shift 12
    cc_gate_call_argv=("$@")
    set --
    . "$g" >/dev/null 2>&1 || exit 9  # lint-harness-global-collisions: child-shell
    set +e
    unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
    MANIFEST=$mf; RUN_ID=$rid; RUN_DIR=$rd; LEDGER=$led; GRANT=$gr
    DOC=$cdoc; DOC_KEY=$ckey; DOC_DIR=$cdir; DOC_BASE=$cdb; DOC_SLUG=$cslug; BASE=$cbase
    "${cc_gate_call_argv[@]}"
  ' _ "$gate" "$MANIFEST" "$RUN_ID" "$RUN_DIR" "$LEDGER" "$GRANT" \
    "${DOC:-}" "${DOC_KEY:-}" "${DOC_DIR:-}" "${DOC_BASE:-}" "${DOC_SLUG:-}" "${BASE:-}" "$@"
}

spawn_resume_binding() {
  # spawn_resume_binding <dispatch id> <session id> — the binding the rows that
  # recorded this session carry: an account, `-` for a seat, or nothing. A
  # session no row records, and rows that disagree, are both "nothing" here;
  # the grant check after the router is what refuses them.
  local seg out rc=0
  seg=$(spawn_did_segment "$1")
  out=$(run_gate_call gate_resume_binding_of "$seg" "$2") || rc=$?
  [ "$rc" = "0" ] || return 0
  printf '%s' "$out"
}

spawn_route_grant() {
  # spawn_route_grant <dispatch id> — routing on: ask the router for this launch
  # and leave the answer in SPAWN_ENV, SPAWN_LINEAGE, SPAWN_NONCE (empty when the
  # grant carries no lease), SPAWN_ACCOUNT (`-` for a seat), SPAWN_MINTED (1 when
  # this call made the lease rather than sitting back on its lineage's live one)
  # and SPAWN_BIND (the resume binding as the rows recorded it). Called in this
  # shell, never in a substitution, because it sets those.
  #
  # THE EVENT IS THE CALLER'S, through CC_SPAWN_EVENT on the call, `first` when
  # unset: only the call site knows whether this is a crash retry, a limit
  # reclaim or a resume, and the router answers each differently.
  #
  # 0 on a grant the launch may use. STAGE_SPAWN_PARK_RC, with the reason in
  # STAGE_SPAWN_PARK_REASON, on a WAIT or a PARK and on a resume its binding does
  # not allow — checked whatever the envelope's basis, because the router's
  # live-lease branch hands back the lease's account without reading the
  # binding. A resolver that fails is the same stop it always was.
  local did="$1" event="${CC_SPAWN_EVENT:-first}" kind req prior env verdict reqbind="" dormant
  SPAWN_ENV=""; SPAWN_NONCE=""; SPAWN_ACCOUNT="-"; SPAWN_MINTED=0; SPAWN_BIND=""
  SPAWN_LINEAGE=$(route_lineage_of "$did")
  kind=$(stage_kind_of "$did")
  if [ "$event" = "resume" ]; then
    SPAWN_BIND=$(spawn_resume_binding "$did" "${STAGE_RESUME:-}")
    case "$SPAWN_BIND" in ''|-) ;; *) reqbind=$SPAWN_BIND ;; esac
  fi
  req=$(spawn_route_request "$SPAWN_LINEAGE" "$event" "$kind" "$reqbind") \
    || die "라우터 요청을 만들지 못했습니다 — $did 를 띄우지 않습니다"
  prior=$( { route_lease_of "$(run_pace_root)/leases" "$RUN_ID" "$SPAWN_LINEAGE" 2>/dev/null || true; } \
           | { jq -r '.nonce // empty' 2>/dev/null || true; })
  spawn_lease_retry_sweep
  env=$(route_resolve "$req") || die "계정 리졸버가 정지했습니다 — $did 를 띄우지 않습니다"
  verdict=$(printf '%s' "$env" | jq -r '.verdict // ""' 2>/dev/null || true)
  case "$verdict" in
    GRANT) ;;
    WAIT)
      # A WAIT IS WAITED ON, in this process, on the rule the gate's supervisor
      # follows; only a wait that cannot start, or one that stops, parks.
      if ! spawn_route_wait "$did" "$kind" "$event" "$reqbind" "$env"; then
        warn "$did: $STAGE_SPAWN_PARK_REASON — 띄우지 않습니다"
        return "$STAGE_SPAWN_PARK_RC"
      fi
      env=$WAIT_LOOP_ENV ;;
    PARK)
      STAGE_SPAWN_PARK_REASON=$(wait_router_why "$env")
      STAGE_SPAWN_PARK_UNTIL=$(wait_epoch_iso "$(printf '%s' "$env" | jq -r '.ready_at | if type == "number" then floor | tostring else "" end' 2>/dev/null || true)")
      STAGE_SPAWN_PARK_RECOVERY=$(printf '%s' "$env" | jq -r '.recovery // ""' 2>/dev/null || true)
      warn "$did: $STAGE_SPAWN_PARK_REASON — 띄우지 않습니다"
      return "$STAGE_SPAWN_PARK_RC" ;;
    *) die "라우터가 판정 없는 봉투를 냈습니다 — $did 를 띄우지 않습니다" ;;
  esac
  SPAWN_ENV=$env
  SPAWN_NONCE=$(printf '%s' "$env" | jq -r '.nonce // empty')
  SPAWN_ACCOUNT=$(printf '%s' "$env" | jq -r '.account // "-"')
  if [ -n "$SPAWN_NONCE" ]; then
    [ "$SPAWN_NONCE" = "$prior" ] || SPAWN_MINTED=1
    spawn_lease_note "$did" "$SPAWN_LINEAGE" "$SPAWN_NONCE" \
      || warn "$did: 임대 기록을 쓰지 못했다 — 종단 반납이 이 임대를 찾지 못한다"
  fi
  if [ "$event" = "resume" ] && ! run_gate_call gate_resume_grant_ok "$SPAWN_BIND" "$env"; then
    dormant=$(printf '%s' "$env" | jq -r 'if .dormant == true then "1" else "0" end')
    if [ "$dormant" = "1" ] && [ -n "$SPAWN_BIND" ] && [ "$SPAWN_BIND" != "-" ]; then
      STAGE_SPAWN_PARK_REASON="휴면 구속 — 세션 ${STAGE_RESUME:-} 은 계정 $SPAWN_BIND 에 구속돼 있으나 라우터가 휴면 봉투를 냈다"
    else
      STAGE_SPAWN_PARK_REASON="재부착 구속 불일치 — 구속 ${SPAWN_BIND:-(없음)}, 봉투 계정 $SPAWN_ACCOUNT"
    fi
    warn "$did: $STAGE_SPAWN_PARK_REASON — 띄우지 않습니다"
    spawn_lease_drop "$did" "$SPAWN_MINTED"
    return "$STAGE_SPAWN_PARK_RC"
  fi
  # THE MIGRATION RECORD, written by the gate's one writer on the grant this
  # launch keeps. A migration whose new account cannot be read is no launch:
  # the lease goes back and the stage parks with the lane and the cause.
  local vwhy vrc=0
  vwhy=$(run_gate_call gate_visual_lane_commit "$kind" "$env") || vrc=$?
  # A MOVE THE DOCUMENT'S ACCOUNT RECORD WAITS FOR goes in after it. This path
  # carries no answer card, so the answer line is empty.
  [ "$vrc" != "0" ] \
    || vwhy=$(run_gate_call gate_visual_move_commit "$kind" "$(printf '%s' "$env" | jq -r '.config_dir // empty' 2>/dev/null)" '' "$env") \
    || vrc=$?
  if [ "$vrc" != "0" ]; then
    STAGE_SPAWN_PARK_REASON=${vwhy:-"이관 기록 미작성 — 게이트 호출이 rc=$vrc 로 끝났다"}
    warn "$did: $STAGE_SPAWN_PARK_REASON — 띄우지 않습니다"
    spawn_lease_drop "$did" "$SPAWN_MINTED"
    return "$STAGE_SPAWN_PARK_RC"
  fi
  return 0
}

spawn_lease_note() {
  # spawn_lease_note <dispatch id> <lineage> <nonce> — where the release finds
  # the grant: the launch returns at once and the terminal row is written by
  # another function much later, so the nonce has to outlive this call.
  # Same-directory temporary and `mv`, so a reader never sees half a record.
  local f="$RUN_DIR/$1.lease"
  local tmp="$f.tmp.$$"
  { printf '%s\n%s\n' "$2" "$3" > "$tmp" && mv -f "$tmp" "$f"; } || { rm -f "$tmp" 2>/dev/null; return 1; }
}

spawn_lease_drop() {
  # spawn_lease_drop <dispatch id> <minted 0|1> — a launch that stops after the
  # grant and before the spawn. Releases only a lease this launch minted: a
  # retry that sat back on its lineage's live lease hands back nothing, because
  # the lease is the earlier dispatch's. A release that does not answer 0 keeps
  # the record and leaves the `.lease-retry` marker, so `spawn_lease_retry_sweep`
  # hands the lease back later instead of leaving it live until the run ends.
  local f="$RUN_DIR/$1.lease" lin nonce rc=0
  if [ "${2:-0}" = "1" ] && [ -f "$f" ]; then
    lin=$(sed -n '1p' "$f"); nonce=$(sed -n '2p' "$f")
    route_lease_release "$(run_pace_root)/leases" "$RUN_ID" "$lin" "$nonce" || rc=$?
    if [ "$rc" != "0" ]; then
      warn "$1: 임대 반납이 rc=$rc 로 끝났다 — 기록을 남겨 다시 반납한다"
      : > "$RUN_DIR/$1.lease-retry" 2>/dev/null || warn "$1: 반납 재시도 표지를 쓰지 못했다"
      return 0
    fi
  fi
  rm -f "$f" "$RUN_DIR/$1.lease-retry"
  return 0
}

spawn_lease_release() {
  # spawn_lease_release <dispatch id> — hand back this dispatch's grant after its
  # terminal row. Compare-and-delete on the nonce the launch recorded, so a lease
  # another dispatch has since taken on the same lineage is left alone; the
  # record goes only when the release answered 0, which makes a second call a
  # no-op. A stage still running keeps its lease — its pid is a holder and the
  # reservation is really in use; the run's end collects that record. A release
  # that does not answer 0 leaves the `.lease-retry` marker beside the record,
  # and `spawn_lease_retry_sweep` calls this again; the marker goes with the
  # record when a release answers 0.
  local did="$1" f lin nonce rc=0
  run_routed || return 0
  f="$RUN_DIR/$did.lease"
  if [ ! -f "$f" ]; then
    log "$did: 반납할 임대 기록이 없다 — 반납하지 않는다"
    return 0
  fi
  if stage_alive "$did"; then
    log "$did: 스테이지가 아직 돌고 있어 임대를 반납하지 않는다"
    return 0
  fi
  lin=$(sed -n '1p' "$f"); nonce=$(sed -n '2p' "$f")
  route_lease_release "$(run_pace_root)/leases" "$RUN_ID" "$lin" "$nonce" || rc=$?
  spawn_cost_samples "$did" "$lin"
  if [ "$rc" = "0" ]; then
    rm -f "$f" "$RUN_DIR/$did.lease-retry"
  else
    warn "$did: 임대 반납이 rc=$rc 로 끝났다 — 기록을 남겨 다시 반납한다"
    : > "$RUN_DIR/$did.lease-retry" 2>/dev/null || warn "$did: 반납 재시도 표지를 쓰지 못했다"
  fi
  return 0
}

spawn_lease_retry_sweep() {
  # spawn_lease_retry_sweep — hand back again every lease whose release did not
  # answer 0 (`<did>.lease-retry` beside its record). Called before the driver
  # asks the router and where a lineage ends: a lease left live by a failed
  # release counts as another lineage's live heavy grant in the router's host
  # hold, so it goes back at the next question instead of at the run's end.
  # A record without the marker is not touched, and a stage still running keeps
  # its lease as `spawn_lease_release` decides. A marker whose record is gone
  # goes too.
  local m did
  run_routed || return 0
  for m in "$RUN_DIR"/*.lease-retry; do
    [ -f "$m" ] || continue
    did=$(basename "$m" .lease-retry)
    if [ -f "$RUN_DIR/$did.lease" ]; then
      spawn_lease_release "$did"
    else
      rm -f "$m"
    fi
  done
  return 0
}

spawn_cost_samples() {
  # spawn_cost_samples <dispatch id> <lineage> — one cost sample per stream of
  # this dispatch, taken after the release whatever it answered: the logs can
  # run to hundreds of megabytes and are not read while the reservation is
  # held. EVERY stream, not the newest — a resumed dispatch leaves one per
  # attempt under the same id. The store replaces on (run, log name), so the
  # second call a failed release leads to adds no line. A seat or an account
  # the ledger would not accept writes nothing.
  local did="$1" lin="$2" acct kind p
  acct=$(stage_account_of "$did")
  run_ledger_account_ok "$acct" || return 0
  kind=$(stage_kind_of "$did")
  for p in "$RUN_DIR/log/$did#"*.json; do
    [ -f "$p" ] || continue
    route_cost_sample_put "$(run_pace_root)/costs" --run-id "$RUN_ID" --lineage "$lin" --kind "$kind" \
      --account "$acct" --log "$p" || warn "$did: 비용 표본을 쓰지 못했다 ($(basename "$p"))"
  done
  return 0
}

spawn_lineage_release() {
  # spawn_lineage_release <dispatch id> — the end of a lineage: the dispatch, every
  # `.retry` of it and every implementation fix (`.fix<k>`, with its own retries)
  # that holds a record. A crash retry sits back on the same lease and a limit
  # reclaim replaces it, so the family is released together where the lineage
  # ends, not after the first row. A fix is a lineage of its own to the router,
  # and nothing else collects its record before the run ends.
  local base f n=0
  run_routed || return 0
  spawn_lease_retry_sweep
  base=$(route_lineage_of "$1")
  for f in "$RUN_DIR/$base.lease" "$RUN_DIR/$base".retry*.lease "$RUN_DIR/$base".fix*.lease; do
    [ -f "$f" ] || continue
    n=$((n + 1))
    spawn_lease_release "$(basename "$f" .lease)"
  done
  [ "$n" -gt 0 ] || log "$base: 반납할 임대 기록이 없다 — 반납하지 않는다"
  return 0
}

spawn_lease_release_target() {
  # spawn_lease_release_target <park target> — after a park's row: every record
  # of a dispatch the target names, as the dispatch itself, its lineage, or its
  # segment. Quiet when there is none — most parks follow no launch.
  local target="$1" f did
  run_routed || return 0
  for f in "$RUN_DIR"/*.lease; do
    [ -f "$f" ] || continue
    did=$(basename "$f" .lease)
    if [ "$did" = "$target" ] || [ "$(route_lineage_of "$did")" = "$target" ] \
       || [ "$(spawn_did_segment "$did")" = "$target" ]; then
      spawn_lease_release "$did"
    fi
  done
  return 0
}

spawn_lease_release_run() {
  # spawn_lease_release_run — the run's end, after the collector. Every lease the
  # run still holds, and every record left behind, but only when no stage or
  # supervisor of this run is alive: a park that left its stage running kept
  # that lease on purpose.
  local f p rc=0
  run_routed || return 0
  for f in "$RUN_DIR"/*.pid "$RUN_DIR"/*.sup; do
    [ -f "$f" ] || continue
    p=$(sed -n '1p' "$f" 2>/dev/null || true)
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
      log "런 임대를 거두지 않는다 — $(basename "$f") 의 프로세스가 아직 살아 있다"
      return 0
    fi
  done
  route_lease_release_run "$(run_pace_root)/leases" "$RUN_ID" || rc=$?
  if [ "$rc" != "0" ]; then
    warn "런 임대 회수가 rc=$rc 로 끝났다"
    return 0
  fi
  for f in "$RUN_DIR"/*.lease "$RUN_DIR"/*.lease-retry; do
    [ -f "$f" ] && rm -f "$f"
  done
  return 0
}

reclaim_has_other_account() {
  # reclaim_has_other_account <stage-id> — the last term of the limit-shape reap.
  # In an unrouted run, or a routed one with no inventory, it is
  # `account_has_headroom` itself. With a broken inventory it is no: the router
  # would park the re-dispatch, so the reap would buy nothing. With a valid one
  # it asks the router, without its lock and without touching the table, the
  # question the re-dispatch will ask — the same lineage under `limit-reclaim`,
  # which leaves the exhausted account out — and says yes only when that answer
  # is a known-room grant on an account other than the one this stage runs on.
  # An account the router admits without knowing its usage is not room, and
  # neither is a grant whose five-hour window the router took as unlimited from
  # cost-sample evidence (`order.five_hour_basis == "evidence"`): that headroom
  # is an estimate of five-hour usage, not a reading of it.
  local s="$1" inv irc=0 req env prev
  run_routed || { account_has_headroom; return $?; }
  inv="$RUN_DIR/inventory.json"
  [ -e "$inv" ] || { account_has_headroom; return $?; }
  route_inventory_check "$inv" 2>/dev/null || irc=$?
  case "$irc" in
    0) ;;
    1) return 1 ;;
    *) account_has_headroom; return $? ;;
  esac
  req=$(spawn_route_request "$(route_lineage_of "$s")" limit-reclaim "$(stage_kind_of "$s")" "") || return 1
  env=$(route_gather_context "$req" "$(resolve_account 2>/dev/null)" | route_decide 2>/dev/null) || return 1
  prev=$(sed -n '4p' "$RUN_DIR/$s.window" 2>/dev/null || true)
  printf '%s' "$env" | jq -e --arg prev "$prev" '
    .verdict == "GRANT" and .basis == "reassigned-after-limit" and .admitted_as == "known"
    and (.dormant != true) and ((.account // "") != "") and (.account != $prev)
    and ((.order.five_hour_basis? // null) != "evidence")' >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Notification seat. Three operations. `can_send` is a ONE-TIME adapter choice
# at run start, never a per-call gate: a per-call probe is exactly where
# fail-open dies, because an ambiguous probe reads as "cannot send" and that
# silence is indistinguishable from a channel failure.
# ---------------------------------------------------------------------------
NOTIFY_ADAPTER=""

notify_probe() {
  # The driver has no tool inventory, so a push adapter would be reachable only
  # by dispatching a stage whose ENTIRE delegated purpose is the notification
  # and whose payload the driver wrote. A working stage that also notifies is
  # forbidden without exception.
  #
  # THAT ADAPTER IS NOT SEATED, and the reason is recorded rather than deferred:
  # the shared operating rules forbid a spawned agent from deciding whether a
  # banner reaches the user, and a notification-only stage is a spawned agent.
  # The seat is real and a future in-process implementation drops into it; what
  # is NOT claimed is that the current run can wake a sleeping user.
  #
  # The consequence is stated plainly so nothing downstream assumes otherwise:
  # **the push path may not reach a sleeping user at all.** That is survivable
  # only because delivery confirmation was never in this seat's contract — the
  # morning report is the source of truth, and every notify_send below writes
  # there FIRST and treats the banner as a courtesy.
  NOTIFY_ADAPTER="report-only"
  log "알림 어댑터: $NOTIFY_ADAPTER (푸시 좌석 미착석 — 아침 보고서가 진실의 출처)"
}

notify_send() {
  # Report FIRST, banner second — including for the immediate-call events. The
  # ordering is the contract, not a convenience: this seat provides no delivery
  # confirmation, so a banner that is written before the report can be the only
  # record of an event nobody ever saw.
  #
  # fail-open, always: a missed banner is acceptable, a halted workflow is not.
  local title="$1" body="$2"
  report_append "알림" "$title — $body"
  case "$NOTIFY_ADAPTER" in
    report-only|none) return 0 ;;
  esac
  warn "알림 어댑터 '$NOTIFY_ADAPTER' 가 배선돼 있지 않습니다 — 보고서에만 남기고 계속합니다"
  return 0
}

notify_cleanup() { return 0; }

# ---------------------------------------------------------------------------
# Morning report. Durable independently of any banner, because the seat's
# contract does not include delivery confirmation — so the report, not the
# banner, is the source of truth.
# ---------------------------------------------------------------------------
report_path() { printf '%s/docs/pipeline-run/%s.md' "$BASE" "$RUN_ID"; }

report_append() {
  local kind="$1" text="$2"
  REPORT=$(report_path)
  mkdir -p "$(dirname "$REPORT")"
  [ -f "$REPORT" ] || printf '# 파이프라인 아침 보고서 — %s\n\n' "$RUN_ID" > "$REPORT"
  printf -- '- **%s** (%s): %s\n' "$kind" "$(now_iso)" "$text" >> "$REPORT"
}

report_visual_migration() {
  # report_visual_migration — one `시각 발행 이관` line per `**이관**` line of
  # the run-local migration record. The `**이관**` line is written when the
  # grant is, so whether the canvases actually moved is read from that
  # migration's progress file `visual-migration/<s>.md`: `**완료**: 예` there is
  # a finished migration, anything else one that did not finish. A record with
  # only a `**승계**` line adds nothing — that run inherited a lane, it did not
  # migrate. The new canvases are not shared with anyone, so a line whose new
  # lane is the record's `**레인**` ends with the owner: that lane and the
  # record's `**계정**` address, which a person logs in as to see them. The
  # record holds the latest lane's account only, so an earlier migration's line
  # — its new lane differs from `**레인**` — and a record with no `**계정**`
  # carry no owner rather than a wrong one.
  #
  # A MOVE (the cause `이동`) with the lane `-` was made with routing off and
  # pins no lane: its line reads `이동 → <local part>` instead of `- → -`, and
  # its owner names the account's local part with no lane. A router migration
  # line followed by a move line, whose own migration did not finish, was
  # replaced by the move — the move's line migrates the canvases instead — so
  # it is reported as `이동으로 대체됨`, never as an unfinished migration.
  local rec="$RUN_DIR/visual-lane" lines line rest s pair why from to prog where
  local cur_lane acct owner shown i n
  local -a all=() whys=()
  [ -f "$rec" ] || return 0
  lines=$(grep -E '^\*\*이관\*\*: [0-9]+ · ' "$rec" 2>/dev/null) || return 0
  cur_lane=$(sed -n 's/^\*\*레인\*\*: //p' "$rec" 2>/dev/null | tail -n 1)
  acct=$(sed -n 's/^\*\*계정\*\*: //p' "$rec" 2>/dev/null | tail -n 1)
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    all+=("$line")
    rest=${line#\*\*이관\*\*: }
    rest=${rest#* · }; rest=${rest#* · }
    whys+=("${rest%% · *}")
  done <<EOF
$lines
EOF
  n=${#all[@]}
  for (( i = 0; i < n; i++ )); do
    line=${all[$i]}
    rest=${line#\*\*이관\*\*: }
    s=${rest%% · *}; rest=${rest#* · }
    pair=${rest%% · *}; rest=${rest#* · }
    why=${rest%% · *}
    from=${pair%% → *}; to=${pair##* → }
    prog="$RUN_DIR/visual-migration/$s.md"
    shown="$from → $to"
    if [ "$why" = 이동 ] && [ "$from" = "-" ] && [ "$to" = "-" ]; then
      shown="이동 → ${acct%%@*}"
    fi
    owner=""
    if [ -n "$acct" ] && [ "$to" = "$cur_lane" ]; then
      if [ "$to" = "-" ]; then
        owner=" — 새 캔버스는 계정 ${acct%%@*} 소유이고 공유되지 않았습니다 — 그 계정으로 claude.ai 에 로그인해 봅니다"
      else
        owner=" — 새 캔버스는 레인 $to 의 계정 $acct 소유이고 공유되지 않았습니다 — 그 계정으로 claude.ai 에 로그인해 봅니다"
      fi
    fi
    if grep -qxF '**완료**: 예' "$prog" 2>/dev/null; then
      where=$(report_visual_latest_verdict)
      [ -n "$where" ] || where=$(visual_sidecar_path "${DOC:-}" 2>/dev/null || printf '(사이드카 경로 없음)')
      report_append "시각 발행 이관" "계정을 이관했고 캔버스 URL 이 바뀌었습니다 — $shown($why), 새 URL 은 $where$owner"
    elif [ "$why" != 이동 ] && [ $(( i + 1 )) -lt "$n" ] && [ "${whys[$(( i + 1 ))]}" = 이동 ]; then
      report_append "시각 발행 이관" "이동으로 대체됨 — $shown($why) 의 캔버스 이관은 뒤이은 계정 이동이 대신했습니다"
    else
      report_append "시각 발행 이관" "계정 이관이 정해졌으나 캔버스 이관이 끝나지 않았습니다 — $shown($why), 진행 파일 $prog$owner"
    fi
  done
}

report_visual_latest_verdict() {
  # report_visual_latest_verdict — the newest halt record of this run that is a
  # `시각-판정` stop, where the visual publish stage writes the new URLs after a
  # migration. Nothing when there is none.
  local f best=""
  for f in "$RUN_DIR"/halt/*.md; do
    [ -f "$f" ] || continue
    grep -qF '시각-판정' "$f" 2>/dev/null || continue
    if [ -z "$best" ] || [ "$f" -nt "$best" ]; then best=$f; fi
  done
  printf '%s' "$best"
}

# ---------------------------------------------------------------------------
# Blocked queue. Nothing here wakes anyone.
# ---------------------------------------------------------------------------
# The falsifiability clause, made mechanical. Every park NAMES its scope and its
# cause, and a park that cannot name both is not a decision — it is a bug. So an
# unrecognised value is a hard error rather than a quiet default: these arguments
# are literals written by this driver, which makes a bad one a code defect a test
# catches, never a runtime input.
#
#   act  — a terminal act is blocked (unauthorized, a failed check, a protection
#          rule, an act budget). Stops THAT ACT and nothing else; the segment's
#          artifacts survive and it is reported as 완성-미착지.
#   cone — a premise downstream work stands on has been refuted (no artifact, a
#          crash, an invalid review, the cycle budget, a file-set escape, an
#          identity's park rung). Stops what depends on that premise; siblings
#          not derived from it keep running.
#   run  — the run cannot judge the state a later irreversible act would
#          transform, or its own anchor is invalid (audit failure, plan failure,
#          an apply of unknown outcome). Stops the DECLARED blast radius.
#
# The anti-rule is what makes this bite: A BLOCKED ACT NEVER ESCALATES to a cone
# or a run stop, and the absence of an answer is not a cause. Without it one
# cutpoint typo parks every segment and the night produces nothing; with it every
# segment reaches PR and N blocked merges pile up in the morning report next to
# the commands that finish them.
readonly PARK_SCOPES="act cone run"
# `|`-separated, not space-separated: `거절 소진` carries a space, and a space
# list would also accept `거절` and `소진` alone. It is the cause of a scope that
# a model refusal ended twice — a `막힘` with its own name, so the morning can
# count it, and like `막힘` it is not an invalidation.
readonly PARK_CAUSES="막힘|무효화|불명|거절 소진"

park() {
  # park <target> <scope> <cause> <reason> <observed> [<resume command>]
  #      [<anchor segment>] [<basis>] [<issue url>] [<unmet predecessors>]
  #      [<re-kickoff cause>] [<fix site>]
  # The seventh to twelfth fields are written only when given, so a call with
  # six arguments writes the same bytes it always did. The anchor is what a
  # cone reader matches on; the basis carries a deadline park's lineage or a
  # residual park's class; the issue is the one a `리뷰 잔여` park filed; the
  # unmet predecessors, comma-joined, mark a dependency park and are what the
  # gate's `P0잔존` selector reads — the free sentence in `관측` is never parsed.
  # The re-kickoff cause is the token `run_end_park_cause` hands the end row
  # when the walk ends on this park. The fix site (`-` or empty for none) is
  # the gate's judgment of where the stop is to be fixed; only `대상 레포`
  # is given here, by the apply's target defect, and it carries the judge and
  # the signal of `apply_target_judgment` with it.
  local target="$1" scope="$2" cause="$3" reason="$4" observed="$5" recmd="${6:-(없음)}"
  local anchor="${7:-}" basis="${8:-}" issue="${9:-}" unmet="${10:-}" rekick="${11:-}" fix="${12:-}"
  local -a extra=()
  [ "$fix" != "-" ] || fix=""
  if [ -n "$fix" ]; then
    [ "$fix" = "대상 레포" ] || die "park 고칠 곳은 대상 레포만 받는다: '$fix' (대상 $target)"
    local fl
    while IFS= read -r fl; do [ -z "$fl" ] || extra+=("$fl"); done <<EOF
$(apply_target_judgment)
EOF
  fi
  case " $PARK_SCOPES " in *" $scope "*) : ;; *) die "park 스코프를 지명하지 못했다: '$scope' (대상 $target)" ;; esac
  case "|$PARK_CAUSES|" in *"|$cause|"*) : ;; *) die "park 원인을 지명하지 못했다: '$cause' (대상 $target)" ;; esac
  [ -z "$anchor" ] || extra+=("앵커 세그먼트=$anchor")
  [ -z "$basis" ] || extra+=("근거=$basis")
  [ -z "$issue" ] || extra+=("이슈=$issue")
  [ -z "$unmet" ] || extra+=("미완 선행=$unmet")
  [ -z "$rekick" ] || extra+=("재킥 원인=$rekick")
  ledger_row 'blocked' "대상=$target" "스코프=$scope" "원인=$cause" \
    "사유=$reason" "관측=$observed" "재개 명령=$recmd" ${extra[@]+"${extra[@]}"}
  report_append "보류" "$target — [$scope/$cause] $reason — $observed"
  log "park: $target ($scope/$cause · $reason)"
  # The park row is the terminal row of whatever it names, so the leases of the
  # dispatches it names go back here. A stage the park leaves running keeps its
  # own; `spawn_lease_release` checks.
  spawn_lease_release_target "$target"
}

# ---------------------------------------------------------------------------
# Design-document lock. Advisory and DETECTING, not preventing: correctness
# still rests on the composition rule that puts every residual verification item
# in ONE segment. What this buys is a loud failure instead of a silent lost
# update.
# ---------------------------------------------------------------------------
with_doc_lock() {
  local rc=0 tool
  tool=$(lock_tool)
  [ -n "$tool" ] || { warn "이 플랫폼에는 선택된 잠금 도구가 없습니다"; return 1; }
  # SELECTION NAMES THE PLATFORM'S LOCK; IT DOES NOT OBSERVE THE FILE. `lock_tool`
  # answers "what does this platform use" from the platform predicate alone, and
  # the suite drives the darwin branches on any runner by injecting the host OS —
  # so on a linux runner this line is reached with a BSD path that is not there.
  # Without the check the locked command fails with an exit code that belongs to
  # neither the lock nor the command, and the caller cannot tell "busy" from
  # "the tool is missing". The ledger writers already make this exact check;
  # this is the same one, so the three places agree.
  [ -x "$tool" ] || { warn "선택된 잠금 도구가 이 호스트에 없습니다: $tool"; return 1; }
  "$tool" -k -t 0 "$RUN_DIR/designdoc.lock" "$@" || rc=$?
  if [ "$rc" = "$LOCK_BUSY_EXIT" ]; then
    # 75 is not "the lock did its job, wait your turn" — it is "the plan was
    # wrong". Blocking here would serialize two read-modify-writes that were
    # each composed against pre-conflict bytes, leaving a serialized but still
    # incorrect document.
    return "$LOCK_BUSY_EXIT"
  fi
  return "$rc"
}

# ---------------------------------------------------------------------------
# Design document size contract — one table, read by the driver, the gate and
# the re-kickoff judgment (the last two source this file).
#
# A stage that reads the whole design document has a byte budget for what it
# reads before the document plus the document itself. `doc_size_ceiling` is
# what each kind's lead reads before the document; the document's threshold is
# the budget minus that, and the warning threshold is the threshold minus the
# warning band. Kinds outside the table have no threshold and are not checked.
#
# THE DOCUMENT IS THE MANIFEST'S, resolved against the main worktree (`DOC`). A
# segment worktree holds no copy of an untracked `docs/`, so its path is never
# the one measured. A run with no document (`DOC` empty) is not checked; a
# document that is named but cannot be read blocks as `읽기 불가`.
# ---------------------------------------------------------------------------
DOC_SIZE_BUDGET=485000
DOC_SIZE_WARN_BAND=24000

doc_size_ceiling() {
  case "$1" in
    audit)      printf '162000' ;;
    reconverge) printf '196000' ;;
    implement)  printf '180000' ;;
  esac
}

doc_size_threshold() {
  # doc_size_threshold <kind> — `<threshold>\t<warning threshold>`, empty for a
  # kind outside the table.
  local c
  c=$(doc_size_ceiling "$1")
  [ -n "$c" ] || return 0
  printf '%s\t%s' "$((DOC_SIZE_BUDGET - c))" "$((DOC_SIZE_BUDGET - c - DOC_SIZE_WARN_BAND))"
}

doc_size_bytes() {
  # doc_size_bytes <doc> — the byte count, empty when the file is absent or
  # unreadable.
  [ -f "$1" ] && [ -r "$1" ] || return 0
  LC_ALL=C wc -c < "$1" 2>/dev/null | tr -d ' ' || true
}

doc_size_verdict() {
  # doc_size_verdict <kind> <doc> — one line `<verdict>\t<bytes>\t<threshold>\t<warning>`,
  # the verdict one of `통과`·`경고`·`초과`·`읽기 불가`. Nothing for a kind
  # outside the table.
  local th t w b v
  th=$(doc_size_threshold "$1")
  [ -n "$th" ] || return 0
  t=${th%%	*}; w=${th#*	}
  b=$(doc_size_bytes "$2")
  if [ -z "$b" ]; then v='읽기 불가'
  elif [ "$b" -ge "$t" ]; then v='초과'
  elif [ "$b" -ge "$w" ]; then v='경고'
  else v='통과'
  fi
  printf '%s\t%s\t%s\t%s' "$v" "$b" "$t" "$w"
}

doc_size_min_threshold() {
  # doc_size_min_threshold <field 1|2> — the lowest threshold (1) or warning
  # threshold (2) over the three kinds.
  local k th m="" v
  for k in audit reconverge implement; do
    th=$(doc_size_threshold "$k")
    [ "$1" = 1 ] && v=${th%%	*} || v=${th#*	}
    if [ -z "$m" ] || [ "$v" -lt "$m" ]; then m=$v; fi
  done
  printf '%s' "$m"
}

doc_size_kind_of() {
  # doc_size_kind_of <stage id> — the size-table kind of a driver dispatch:
  # the audit, every re-convergence (the in-segment `S1R:<seg>:<cycle>` too)
  # and the implementation. Empty for every other stage. `stage_kind_of`, which
  # chooses the settings variant, is a different reading and stays as it is.
  local head="${1%%:*}"
  head=${head%%#*}
  case "$head" in
    S2)                   printf 'audit' ;;
    S4)                   printf 'implement' ;;
    "S1'"|S1R|S0R|S2R)    printf 'reconverge' ;;
  esac
}

doc_size_skill_of() {
  case "$1" in
    audit)      printf 'design-audit-unattended' ;;
    reconverge) printf 'design-reconverge' ;;
    implement)  printf 'implement-unattended' ;;
  esac
}

doc_size_check() {
  # doc_size_check <kind> <doc> — reads the document ONCE into a private copy and
  # judges that copy, so the verdict, the byte count and the digest a halt record
  # carries all come from the same bytes. Sets DOC_SIZE_VERDICT (the
  # `doc_size_verdict` line) and DOC_SIZE_COPY (the copy's path, empty when the
  # document could not be read); the caller removes the copy with
  # `doc_size_release`. Returns 0 to dispatch, 1 to block, 2 when nothing was
  # checked (no document, or a kind outside the table).
  local th
  DOC_SIZE_VERDICT=""; DOC_SIZE_COPY=""
  [ -n "$2" ] || return 2
  th=$(doc_size_threshold "$1")
  [ -n "$th" ] || return 2
  if [ -f "$2" ] && [ -r "$2" ]; then
    DOC_SIZE_COPY=$(mktemp "${TMPDIR:-/tmp}/cc-docsize.XXXXXX" 2>/dev/null) || DOC_SIZE_COPY=""
    if [ -n "$DOC_SIZE_COPY" ] && ! cat "$2" > "$DOC_SIZE_COPY" 2>/dev/null; then
      rm -f "$DOC_SIZE_COPY"; DOC_SIZE_COPY=""
    fi
  fi
  if [ -n "$DOC_SIZE_COPY" ]; then
    DOC_SIZE_VERDICT=$(doc_size_verdict "$1" "$DOC_SIZE_COPY")
  else
    DOC_SIZE_VERDICT=$(printf '읽기 불가\t\t%s' "$th")
  fi
  case "${DOC_SIZE_VERDICT%%	*}" in
    초과|'읽기 불가') return 1 ;;
  esac
  return 0
}

doc_size_release() {
  [ -z "${DOC_SIZE_COPY:-}" ] || rm -f "$DOC_SIZE_COPY"
  DOC_SIZE_COPY=""
}

doc_size_measure() {
  # doc_size_measure <kind> <doc> — `<bytes>/<threshold>` for the `문서 크기`
  # field, empty when the kind has no threshold or the document cannot be read.
  local v b t
  v=$(doc_size_verdict "$1" "$2")
  [ -n "$v" ] || return 0
  b=$(printf '%s' "$v" | cut -f2); t=$(printf '%s' "$v" | cut -f3)
  [ -n "$b" ] || return 0
  printf '%s/%s' "$b" "$t"
}

doc_size_field() {
  # doc_size_field <dispatch id> — `문서 크기=<bytes>/<threshold>` from the value
  # `stage_spawn` recorded right before it launched this attempt, empty when it
  # recorded none.
  local v=""
  [ -f "$RUN_DIR/$1.docsize" ] && v=$(cat "$RUN_DIR/$1.docsize" 2>/dev/null || true)
  [ -n "$v" ] || return 0
  printf '문서 크기=%s' "$v"
}

doc_size_warn_field() {
  # doc_size_warn_field <dispatch id> — after a re-convergence: when the document
  # now stands at or above the lowest warning threshold, print the
  # `크기 경고=<bytes>/<warning threshold>` field and add one line to the morning
  # report. Nothing otherwise.
  local b w
  [ -n "${DOC:-}" ] || return 0
  b=$(doc_size_bytes "$DOC")
  [ -n "$b" ] || return 0
  w=$(doc_size_min_threshold 2)
  [ "$b" -ge "$w" ] || return 0
  report_append '문서 크기 경고' "$1 뒤 설계 문서 $DOC 가 $b 바이트로 경고 문턱 $w 이상입니다 — 다음 감사·재수렴·구현 파견이 막히기 전에 정리를 검토하십시오" >/dev/null 2>&1 || true
  printf '크기 경고=%s/%s' "$b" "$w"
}

doc_tidy_reviewed_copy() {
  # doc_tidy_reviewed_copy <doc> — the frozen copy the last audit read
  # (`<base>/docs/design-audit/audited/{slug}.md`), printed only when it exists
  # and its sha256 equals the `frozen-sha256` of the audit report
  # `<base>/docs/design-audit/{slug}.md`. Empty otherwise. Every caller that
  # plans or tidies passes it as `--reviewed` exactly when it is not empty, so
  # the record's estimate, the answer's estimate and the tidy itself agree.
  local copy rep want have
  [ -n "$1" ] && [ -n "${BASE:-}" ] && [ -n "${DOC_SLUG:-}" ] || return 0
  copy="$BASE/docs/design-audit/audited/$DOC_SLUG.md"
  rep="$BASE/docs/design-audit/$DOC_SLUG.md"
  [ -f "$copy" ] && [ -f "$rep" ] || return 0
  want=$({ grep -oE 'frozen-sha256[^0-9a-f]*[0-9a-f]{64}' "$rep" 2>/dev/null || true; } | sed -n '1p' | { grep -oE '[0-9a-f]{64}$' || true; })
  [ -n "$want" ] || return 0
  have=$(shasum -a 256 "$copy" 2>/dev/null | cut -d' ' -f1)
  [ "$have" = "$want" ] || return 0
  printf '%s' "$copy"
}

doc_tidy_bin() { printf '%s/doc-tidy.py' "$ORCH_DIR"; }

doc_tidy_plan_expected() {
  # doc_tidy_plan_expected <file> <doc> — the size `doc-tidy.py plan` expects for
  # <file> once tidied, with the frozen copy of <doc> as `--reviewed` when there
  # is one. Fails (prints nothing) when the tool fails or does not run.
  local rv out
  rv=$(doc_tidy_reviewed_copy "$2")
  out=$("$(doc_tidy_bin)" plan "$1" ${rv:+--reviewed "$rv"} 2>/dev/null) || return 1
  out=$(printf '%s\n' "$out" | sed -n 's/^expected=\([0-9][0-9]*\)$/\1/p' | sed -n '1p')
  [ -n "$out" ] || return 1
  printf '%s' "$out"
}

segment_other_live_plan() {
  # segment_other_live_plan <segment|-> — 0 when some segment of this run other
  # than <segment>, not finished, holds a live plan (`segment_process_b`), 1
  # otherwise. A run-scope key passes `-` and every segment is looked at. Order
  # does not matter. A driver run reads `plan.tsv`, `done.txt` and
  # `skipped.txt`; a router run (no `plan.tsv`) reads the ledger's `segment`
  # rows, a segment being finished when its last row's state is 머지됨, 완료 or
  # 건너뜀. With no segment yet the answer is 1. Read whenever called, so the
  # record writer and the answer's structural check each see the rows standing
  # at their own moment.
  local s="$1" seg rest
  if [ -f "$RUN_DIR/plan.tsv" ]; then
    while IFS="$(printf '\t')" read -r seg rest; do
      [ -n "$seg" ] || continue
      [ "$seg" = "$s" ] && continue
      grep -qxF "$seg" "$RUN_DIR/done.txt" 2>/dev/null && continue
      grep -qxF "$seg" "$RUN_DIR/skipped.txt" 2>/dev/null && continue
      segment_process_b "$seg" && return 0
    done < "$RUN_DIR/plan.tsv"
    return 1
  fi
  while IFS= read -r seg; do
    [ -n "$seg" ] || continue
    [ "$seg" = "$s" ] && continue
    segment_process_b "$seg" && return 0
  done <<EOF
$({ run_section_rows 'segment' || true; } | awk '
  {
    id = ""; st = ""
    n = split($0, f, / \| /)
    for (i = 1; i <= n; i++) {
      if (f[i] ~ /^id=/) { id = f[i]; sub(/^id=/, "", id) }
      else if (f[i] ~ /^상태=/) { st = f[i]; sub(/^상태=/, "", st) }
    }
    if (id == "") next
    if (!(id in last)) order[++k] = id
    last[id] = st
  }
  END {
    for (i = 1; i <= k; i++) {
      id = order[i]
      if (last[id] != "머지됨" && last[id] != "완료" && last[id] != "건너뜀") print id
    }
  }')
EOF
  return 1
}

doc_size_halt_write() {
  # doc_size_halt_write <stage id with attempt> <kind> <doc> <segment|-> — write
  # the pre-dispatch size halt record at `${RUN_DIR}/halt/<stage id>.md`,
  # atomically, from DOC_SIZE_VERDICT and DOC_SIZE_COPY as `doc_size_check` left
  # them. The caller has already claimed the attempt; this function claims
  # nothing. `**재호출 명령**` is `(없음)`: the answer routes dispatch again.
  local sid="$1" kind="$2" doc="$3" seg="$4"
  local v b t w skill sha="(없음)" exp="" tidy=0 rec_none="" dir tmp
  v=$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f1)
  b=$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f2)
  t=$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f3)
  w=$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f4)
  skill=$(doc_size_skill_of "$kind")
  dir="$RUN_DIR/halt"
  mkdir -p "$dir" || return 1
  if [ "$v" != '읽기 불가' ]; then
    sha=$(shasum -a 256 "$DOC_SIZE_COPY" 2>/dev/null | cut -d' ' -f1)
    [ -n "$sha" ] || sha="(없음)"
    case "$kind" in
      audit|reconverge)
        exp=$(doc_tidy_plan_expected "$DOC_SIZE_COPY" "$doc") || exp=""
        if [ -z "$exp" ]; then
          rec_none='정리 예상 크기를 잴 수 없어(doc-tidy plan 실패), 큰 문맥 재파견과 런 밖 처리 가운데 사람이 골라야 합니다'
        elif [ "$exp" -ge "$t" ]; then
          rec_none='정리만으로는 문턱 아래로 내려가지 않아, 큰 문맥 재파견과 런 밖 처리 가운데 사람이 골라야 합니다'
        elif segment_other_live_plan "$seg"; then
          rec_none='계획을 가진 다른 세그먼트가 있어 정리하면 그 계획이 무효가 되므로, 큰 문맥 재파견과 런 밖 처리 가운데 사람이 골라야 합니다'
        else
          tidy=1
        fi
        ;;
      *)
        rec_none='구현 파견 앞에서는 문서를 정리하지 않으므로, 큰 문맥 재파견과 런 밖 처리 가운데 사람이 골라야 합니다'
        ;;
    esac
  fi
  tmp=$(mktemp "$dir/.doc-size-halt.XXXXXX") || return 1
  {
    printf '<!-- cc-pipeline-halt v1; writer=gate; reader=orchestrator; stage=%s; run=%s -->\n' "$sid" "$RUN_ID"
    printf '**중단 시각**: %s\n' "$(now_iso)"
    printf '**스킬**: %s\n' "$skill"
    if [ "$v" = '읽기 불가' ]; then
      printf '**스텝**: 파견 전 / 문서 읽기 불가\n'
      printf '**분류**: gate-unanswerable\n'
      printf '**질문 문면**: 문서 %s 를 읽을 수 없어 %s 을 띄우지 않았습니다. 어떻게 할까요?\n' "$doc" "$skill"
      printf '**선택지**:\n'
      printf -- '- `런 밖에서 처리` — 이 키를 보류로 두고, 사람이 런 밖에서 문서를 줄이거나 처리합니다.\n'
      printf '**추천**: (없음) — 문서를 되살릴지는 사람이 정합니다\n'
      printf '**추천 근거**: (없음)\n'
      printf '**선택지 리스크**: `런 밖에서 처리` — 이 키와 거기에 기대는 단계가 아침까지 멈춥니다\n'
      printf '**하네스 오류**: (없음)\n'
      printf '**관측 상세**: 문서=%s / 바이트=(없음) / 문턱=%s / 경고 문턱=%s / 정리 예상=(없음) / 종류=%s / 문서 사전 sha256=(없음)\n' \
        "$doc" "$t" "$w" "$kind"
    else
      printf '**스텝**: 파견 전 / 문서 크기 초과\n'
      printf '**분류**: gate-unanswerable\n'
      printf '**질문 문면**: 문서 %s 가 %s 바이트로 %s 의 문턱 %s 을 넘어 스테이지를 띄우지 않았습니다. 어떻게 할까요?\n' \
        "$doc" "$b" "$skill" "$t"
      printf '**선택지**:\n'
      [ "$tidy" = 0 ] || printf -- '- `정리 후 재파견` — 결정·계약 문장을 바꾸지 않고 대체된 문장 괄호와 해결된 보류 항목의 논의 본문을 보관 파일로 옮긴 뒤 같은 스테이지를 다시 띄웁니다. 정리 뒤 예상 크기는 %s 바이트입니다.\n' "$exp"
      printf -- '- `큰 문맥으로 재파견` — 큰 문맥 창 모델로 같은 스테이지를 이번 한 번 다시 띄웁니다. 비용이 크고, 계정 레인에 따라 쓰지 못할 수 있습니다.\n'
      printf -- '- `런 밖에서 처리` — 이 키를 보류로 두고, 사람이 런 밖에서 문서를 줄이거나 처리합니다.\n'
      if [ "$tidy" = 1 ]; then
        printf '**추천**: `정리 후 재파견` — 정리 뒤 %s 바이트로 문턱 %s 아래로 내려갑니다\n' "$exp" "$t"
        printf '**추천 근거**: 기기 사실:doc-tidy plan 예상 크기=%s 문턱=%s\n' "$exp" "$t"
        printf '**선택지 리스크**: `정리 후 재파견` — 옮긴 논의 본문을 감사가 더는 보지 못합니다 / '
      else
        printf '**추천**: (없음) — %s\n' "$rec_none"
        printf '**추천 근거**: (없음)\n'
        printf '**선택지 리스크**: '
      fi
      printf '`큰 문맥으로 재파견` — 비용이 크고, 레인이 거부하면 크래시로 끝나 키가 파킹됩니다 / `런 밖에서 처리` — 이 키와 거기에 기대는 단계가 아침까지 멈춥니다\n'
      printf '**하네스 오류**: (없음)\n'
      printf '**관측 상세**: 문서=%s / 바이트=%s / 문턱=%s / 경고 문턱=%s / 정리 예상=%s / 종류=%s / 문서 사전 sha256=%s\n' \
        "$doc" "$b" "$t" "$w" "${exp:-(없음)}" "$kind" "$sha"
    fi
    printf '**재호출 명령**: (없음)\n'
    printf '**후속**: 보류 큐\n'
    printf '<!-- /cc-pipeline-halt v1 -->\n'
  } > "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$dir/$sid.md" || { rm -f "$tmp"; return 1; }
  printf '%s' "$dir/$sid.md"
}

doc_size_reason() {
  # doc_size_reason — the park reason a size block hands the driver's callers.
  case "$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f1)" in
    '읽기 불가') printf '파견 전 / 문서 읽기 불가 — 설계 문서를 읽을 수 없어 띄우지 않았다' ;;
    *) printf '파견 전 / 문서 크기 초과 — 설계 문서 %s 바이트가 문턱 %s 이상이라 띄우지 않았다' \
         "$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f2)" "$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f3)" ;;
  esac
}

doc_size_spawn_gate() {
  # doc_size_spawn_gate <dispatch id> <kind> <pinned 0|1> — the driver's
  # pre-dispatch size check. 0 to launch, with DOC_SIZE_LAST holding
  # `<bytes>/<threshold>` for the row (empty when nothing was checked). 1 when
  # blocked: the attempt is pinned (unless the caller already pinned it), the
  # halt record and this attempt's `stage-result` row (`종단 부류=의도된 park`,
  # `차단=파견 전`, the kind's usual `종류=`) are written, and
  # STAGE_SPAWN_PARK_REASON carries the cause for the caller's park row.
  local stage="$1" kind="$2" pinned="$3" rc=0 attempt seg head b t rec
  DOC_SIZE_LAST=""
  doc_size_check "$kind" "${DOC:-}" || rc=$?
  b=$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f2); t=$(printf '%s' "$DOC_SIZE_VERDICT" | cut -f3)
  if [ "$rc" != 1 ]; then
    [ -z "$b" ] || DOC_SIZE_LAST="$b/$t"
    doc_size_release
    return 0
  fi
  if [ "$pinned" = 1 ] && [ -f "$RUN_DIR/$stage.attempt" ]; then
    attempt=$(cat "$RUN_DIR/$stage.attempt")
  else
    attempt=$(stage_pin_attempt "$stage")
  fi
  case "$stage" in *:*) seg=$(printf '%s' "$stage" | cut -d: -f2) ;; *) seg=- ;; esac
  head="${stage%%:*}"
  rec=$(doc_size_halt_write "$stage#$attempt" "$kind" "$DOC" "$seg") \
    || warn "$stage: 문서 크기 중단 기록을 쓰지 못했다"
  # No session was launched, so no judgment follows this row to absorb.
  ledger_row 'stage-result' "세그먼트=$seg" "스테이지=$head" "파견 id=$stage" "차단=파견 전" \
    $( [ "$kind" = implement ] || printf '%s' "종류=$kind" ) \
    "종료 코드=$STAGE_SPAWN_PARK_RC" "실행 버전=$attempt" \
    "압축 창=$(stage_window_of "$stage")" "레인=$(stage_lane_of "$stage")" "기록자=드라이버" \
    ${b:+"문서 크기=$b/$t"} "종단 부류=의도된 park" \
    || warn "$stage: 크기 차단의 stage-result 행을 쓰지 못했다"
  STAGE_SPAWN_PARK_REASON=$(doc_size_reason)
  STAGE_SPAWN_ALREADY_PARKED=0
  warn "$stage: $STAGE_SPAWN_PARK_REASON${rec:+ — 기록 $rec}"
  doc_size_release
  return 1
}

# ---------------------------------------------------------------------------
# Run worktrees. Every segment runs in its own, serial or parallel alike: two
# concurrent stages in one worktree share HEAD and the index and would walk on
# each other's commits.
# ---------------------------------------------------------------------------
main_root() { dirname "$(cd "$DOC_DIR" && git rev-parse --path-format=absolute --git-common-dir)"; }

# ---------------------------------------------------------------------------
# The repo SET. `main_root()` above derives ONE repository from where the design
# document happens to sit; a run may span several, and the set is DECLARED and
# VERIFIED rather than derived. The grounds are not planner capability, they are
# three facts: a design document contains no absolute path, the single inference
# available is the very convention this replaces, and a worktree-vs-repository
# confusion is invisible to inference while being present in this tree today.
#
# Every lookup below is keyed by ALIAS, and the alias is what survives a
# re-plan: slugs and paths are attributes of a target, the alias is its name.
#
# With no manifest the set is a singleton and the home alias resolves through
# `main_root()`. That is the legacy single-repo run, and it is the ONLY case
# where an undeclared repository is tolerated — under a manifest, a segment
# naming a repository the manifest does not declare gets no worktree at all.
# ---------------------------------------------------------------------------
home_alias() {
  local a
  [ -n "$MANIFEST" ] || { printf '.'; return 0; }
  for a in $(target_aliases); do
    [ "$(target_field "$a" '홈')" = "예" ] && { printf '%s' "$a"; return 0; }
  done
  target_aliases | sed -n '1p'
}

alias_root() {
  local r
  alias_root_into r "$1" || return 1
  printf '%s\n' "$r"
}

alias_root_into() {
  # alias_root_into <out-var> <alias> — what `alias_root` prints, without its
  # newline, assigned to <out-var>; rc 1 when the target row names no main
  # worktree. The common git directory comes from `dir_common_git_into`, so a
  # root asked again within one process asks git once.
  local __ari_wt __ari_cg
  if [ -z "$MANIFEST" ] || [ "$2" = "." ]; then
    printf -v "$1" '%s' "$(main_root)"; return 0
  fi
  target_field_into __ari_wt "$2" '메인 워크트리'
  [ -n "$__ari_wt" ] || return 1
  # `dirname` by parameter expansion, with its answers kept: `.` for an empty
  # value (a worktree git could not read) or one without a slash, `/` for a
  # directory right under the root. The gate resolves a root several times on
  # every act, and the external `dirname` was one process each time.
  dir_common_git_into __ari_cg "$__ari_wt"
  case "$__ari_cg" in
    */*) __ari_cg=${__ari_cg%/*}; [ -n "$__ari_cg" ] || __ari_cg=/ ;;
    *) __ari_cg=. ;;
  esac
  printf -v "$1" '%s' "$__ari_cg"
}

# The `-R` argument. Deriving it from the origin URL is the fallback, not the
# contract: under a manifest the slug is declared, and `gh` inheriting the cwd
# is the defect this replaces — measured, `-R B` from inside repo A returns B's
# pull requests while the same call without it returns A's.
alias_slug() {
  local a="$1" s root
  if [ -n "$MANIFEST" ] && [ "$a" != "." ]; then
    s=$(target_field "$a" '원격 슬러그')
    [ -n "$s" ] && { printf '%s' "$s"; return 0; }
  fi
  root=$(alias_root "$a") || return 1
  ( cd "$root" && git config --get remote.origin.url 2>/dev/null ) \
    | sed -E 's#^git@[^:]*:##; s#^https?://[^/]*/##; s#\.git$##'
}

alias_for_slug() {
  local want="$1" a
  [ -n "$want" ] || { home_alias; return 0; }
  for a in $(target_aliases); do
    [ "$(target_field "$a" '원격 슬러그')" = "$want" ] && { printf '%s' "$a"; return 0; }
  done
  return 1
}

# The declared repository of a planned segment. Shell-built plans carry the
# declaration's `**레포**` slug; planner-built plans leave it empty and inherit
# the home alias, which is what keeps a single-repo run byte-identical to before.
plan_repo() {
  local v
  v=$(awk -F'\t' -v s="$1" '$1 == s { print $2; exit }' "$RUN_DIR/plan.tsv" 2>/dev/null \
    | tr -d '`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  plan_uncell "$v"
}

seg_alias() {
  local slug
  slug=$(plan_repo "$1")
  [ -n "$slug" ] || { home_alias; return 0; }
  [ -n "$MANIFEST" ] || { home_alias; return 0; }
  alias_for_slug "$slug"
}

seg_root() { alias_root "$(seg_alias "$1")"; }
seg_slug() { alias_slug "$(seg_alias "$1")"; }

# Every `gh` call goes through here, and it does two things the bare calls did
# not. It passes `-R`, which beats cwd inheritance (measured: from inside repo A,
# `-R B` returns B's pull requests and the same call without it returns A's), and
# it CAPTURES stderr instead of sending it to /dev/null. The old form turned a
# not-a-repository error into an empty pull-request number, so the driver parked
# with "PR을 찾지 못함" and the actual cause was gone.
GH_STDERR=""
gh_q() {
  local slug="$1"; shift
  local errf out rc
  errf="${RUN_DIR:-${TMPDIR:-/tmp}}/gh.err"
  out=$(gh -R "$slug" "$@" 2>"$errf"); rc=$?
  GH_STDERR=$(cat "$errf" 2>/dev/null || printf '')
  [ -z "$GH_STDERR" ] || warn "gh -R $slug $*: $GH_STDERR"
  printf '%s' "$out"
  return "$rc"
}

wt_path() {
  local seg="$1" root repo
  root=$(seg_root "$seg") || return 1
  repo=$(basename "$root")
  printf '%s/%s%s%s-%s' "$(dirname "$root")" "$repo" "$WORKTREE_INFIX" "$SLUG" "$seg"
}

# Explicit cwd, always. Run from a non-repository directory `git rev-parse`
# fails and this returned `none` BOTH times, so the before/after comparison
# matched and the attribution guard passed VACUOUSLY — the guard reported
# success in exactly the situation it exists to catch.
stash_ref() {
  local root="$1"
  ( cd "$root" 2>/dev/null && git -c core.pager=cat rev-parse --verify refs/stash 2>/dev/null ) \
    || printf 'none'
}

wt_create() {
  local seg="$1" branch="$2" p base al
  al=$(seg_alias "$seg") || al=""
  # Refusing an undeclared alias is what makes the declared set mean anything.
  # Without it the failure shows up as a QUIET WORKTREE LEAK: a tree created
  # under some other repository's parent, never recorded against a target, and
  # therefore never torn down.
  [ -n "$al" ] || {
    warn "$seg: 매니페스트에 선언되지 않은 레포 '$(plan_repo "$seg")' — 워크트리를 만들지 않는다"
    return 1
  }
  p=$(wt_path "$seg") || return 1
  [ -d "$p" ] && { printf '%s' "$p"; return 0; }
  # Branch from the RESOLVED BASE, never from the literal `HEAD`.
  #
  # This is the actual branch point and not a consequence of the two fixes
  # above: `HEAD` is the main worktree's checkout tip, and since this driver
  # deliberately does not fast-forward that tree, the tip does not move for the
  # whole run. Fixing only the fetch and the ref resolution would still leave
  # segment k+1 branching from a commit without k's merge in it.
  base_fetch "$al"
  base=$(base_sha "$al") || { warn "베이스 sha 해소 실패 — 워크트리를 만들지 않는다"; return 1; }
  local root; root=$(alias_root "$al")
  ( cd "$root" && git worktree add -b "$branch" "$p" "$base" >/dev/null 2>&1 ) \
    || ( cd "$root" && git worktree add "$p" "$branch" >/dev/null 2>&1 ) \
    || { warn "워크트리 생성 실패: $p"; return 1; }
  printf '%s' "$p"
}

stash_attribution_check() {
  # An absent refs/stash is a normal "no stash" value, not a violation — this
  # repository has carried one since before the pipeline existed, so a
  # "there must be no stash" check would fail on day one, forever.
  local before="$1" seg_branch="$2" root="$3" after
  after=$(stash_ref "$root")
  [ "$before" = "$after" ] && return 0
  local top
  top=$( cd "$root" 2>/dev/null && git stash list 2>/dev/null | sed -n '1p' )
  case "$top" in
    *"on $seg_branch:"*) warn "세그먼트 브랜치에 귀속된 stash 항목 — 위반"; return 1 ;;
    *" on "*)            log "제3자 stash 활동 기록만 하고 계속: $top"; return 0 ;;
    *)                   warn "stash 귀속 모호 — 보수적으로 위반 판정"; return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Dispatch. Foreground `-p`, one mode. The driver detaches ONCE (itself); a
# stage that outlives its controller is a hazard, not a benefit, because the
# driver cannot reclaim a tree it does not own.
# ---------------------------------------------------------------------------
stage_attempt() {
  # stage_attempt <stage-id> — 1 for a first dispatch, N+1 after N recorded ones.
  #
  # The session uuid is derived rather than stored, and its derivation already
  # takes an attempt number — but nothing ever passed one, so every retry of a
  # stage inside one run resolved to the SAME session id. The CLI then refused to
  # start a session that already existed, and the retry died instantly with a
  # cost of zero and a classification that read like the stage itself had failed.
  #
  # Counted from the ledger rather than a counter file for the same reason the
  # gate counts it there: the ledger is the only state that survives a session
  # cut, and a counter that resets on resume would collide all over again.
  #
  # COUNTED ON THE DISPATCH ID, NOT ON THE STAGE KIND. Those are not the same
  # string for any stage a segment runs: the driver dispatches `S4:<세그먼트>:<사이클>`
  # while the result row carries only `스테이지=S4`. Counting the kind made this
  # function answer 1 forever for every segment stage — measured — so the pin
  # never advanced, a re-dispatch resolved to the previous attempt's path, and
  # the append that keeps a stream from truncating itself concatenated the two
  # transcripts instead. A reader that scans the whole file then answers with the
  # FIRST attempt's bytes, which is a misread the truncating version could not
  # produce: `stage_session_id` hands back the earlier session, and
  # `predicate_reconverge` is CONTROL FLOW, so a crashed second attempt reads
  # true on the first one's terminal literal and the park is skipped.
  #
  # The result row therefore carries the full dispatch id in a field of its own,
  # and `스테이지=` keeps carrying the kind because the gate's readers group on it.
  local stage="$1" n
  n=$( { grep -E '^- `stage-result`' "$LEDGER" 2>/dev/null || true; } \
       | { grep -cF "파견 id=$stage " || true; } )
  printf '%s' "$(( ${n:-0} + 1 ))"
}

stage_attempt_pinned() {
  # The attempt THIS dispatch pinned, with the live count as the fallback for a
  # stage this driver never dispatched. Everything that has to agree with the
  # RUNNING stage reads the pin rather than recounting: the count moves the
  # moment this attempt's result row lands, while the stage keeps the identity it
  # was started with until it is collected.
  local stage="$1"
  if [ -f "$RUN_DIR/$stage.attempt" ]; then cat "$RUN_DIR/$stage.attempt"; else stage_attempt "$stage"; fi
}

stage_pin_attempt() {
  # stage_pin_attempt <stage-id> — pin this dispatch's attempt number, echo it.
  #
  # The ledger count is the starting point, not the answer. A dispatch that died
  # before its result row was written leaves the count where it was, and
  # `segment_cycle` starts every entry at cycle 0 — so resuming one run id
  # re-dispatches the identical id and would land on a path that already holds
  # the previous attempt's stream. Both streams are opened for append, so that
  # collision concatenates rather than replaces. Advancing past every stream
  # already on disk makes the pin monotone without the ledger having to be
  # complete, which is exactly the case a crash leaves behind.
  local stage="$1" n
  n=$(stage_attempt "$stage")
  while [ -e "$RUN_DIR/log/$stage#$n.json" ] || [ -e "$RUN_DIR/log/$stage#$n.err" ]; do
    n=$(( n + 1 ))
  done
  printf '%s\n' "$n" > "$RUN_DIR/$stage.attempt"
  printf '%s' "$n"
}

# ---------------------------------------------------------------------------
# The stage stream's path, SCOPED BY ATTEMPT.
#
# The transcript is the only record of what a stage read and what it concluded,
# and in an unattended run nobody was there to see it happen — so it is not
# replaceable by any other observation. It was keyed on the segment id alone,
# which meant a re-dispatch destroyed the previous attempt's stream at the
# moment it started. The combination that lost the most was the common one: the
# first attempt parks, the second is dispatched to find out why, and dispatching
# it erases the path that led there. The halt record next door was NOT
# attempt-scoped either — it is scoped by `halt_record_path` for the same reason
# and off the same pin, so the two artifacts of one attempt agree about what they
# belong to.
#
# The number is PINNED at dispatch rather than recomputed, because the counter
# it comes from is the ledger's own `stage-result` rows — so it advances the
# moment this attempt's result is recorded, and every reader running after that
# row would resolve to a file that does not exist yet.
#
# The pin also decides the legacy fallback. With no pin the stream is either one
# this driver never dispatched or one left by a driver that predates the
# scoping, and in both cases the unscoped name is the right answer; with a pin
# the scoped name is the only answer, so a fresh dispatch never reads back the
# previous attempt's file while its own is still empty.
stage_log_path() {
  local stage="$1" p
  if [ -f "$RUN_DIR/$stage.attempt" ]; then
    printf '%s/log/%s#%s.json' "$RUN_DIR" "$stage" "$(cat "$RUN_DIR/$stage.attempt")"
    return 0
  fi
  p="$RUN_DIR/log/$stage.json"
  if [ ! -f "$p" ]; then p="$RUN_DIR/log/$stage#$(stage_attempt "$stage").json"; fi
  printf '%s' "$p"
}

# ---------------------------------------------------------------------------
# The witness scratch directories of ONE attempt — the third path derived from
# the same `RUN_DIR` plus attempt pin that `stage_log_path` and
# `halt_record_path` come from.
#
# MATCHED ON THE STAMP, NOT ON THE NAME. `cc-team-witness-init.sh` sanitizes the
# stage id into the directory NAME and writes the raw id into `.attempt` inside
# the directory it just made. Comparing the stamp sets the bytes the driver
# dispatched against the bytes the lead received, so a later change to the
# sanitizing character class cannot make the match silently stop working. The
# stamp observed in a real crash was the unsanitized original, which is what
# makes this the comparison that holds rather than the name.
#
# NEITHER SORTED NOR SELECTED BY mtime. The corpus holds one logical segment
# whose two attempts interleave across twelve hours, and mtime order lies there.
witness_dirs_for_attempt() {
  # witness_dirs_for_attempt <stage-id> <attempt> — one path per line.
  local stage="$1" att="$2" d
  for d in "$RUN_DIR"/cc-team-witness-*/; do
    [ -d "$d" ] || continue
    [ -f "$d.attempt" ] || continue
    [ "$(cat "$d.attempt" 2>/dev/null)" = "$stage#$att" ] || continue
    printf '%s\n' "${d%/}"
  done
}

session_uuid() {
  # session_uuid <stage-id> [attempt] — derived, never stored.
  #
  # Shaped as a real UUID because `--session-id` rejects anything else: a bare
  # 32-hex digest is refused with "Must be a valid UUID" (measured). Shaping the
  # digest keeps the value derivable — which is the whole point, since nothing
  # records it and the transcript has to be findable again from the run id and
  # the stage id alone.
  #
  # The RUN_ID term is load-bearing and its absence was a measured failure, not
  # a theoretical one: without it every run of one document derives the SAME
  # uuid, so the second run dies at its first stage with "Session ID ... is
  # already in use" and the driver stops before doing anything. The run id is
  # therefore the first term of the derivation, ahead of the document key, the
  # stage id and the attempt.
  local h
  h=$(printf '%s|%s|%s|%s' "$RUN_ID" "$DOC_KEY" "$1" "${2:-1}" | shasum -a 256 | cut -c1-32)
  printf '%s-%s-%s-%s-%s' "${h:0:8}" "${h:8:4}" "${h:12:4}" "${h:16:4}" "${h:20:12}"
}

# The progress oracle's file. The session transcript GROWS while a stage runs;
# the `--output-format json` envelope does not — it is written once, at exit.
# Polling the envelope therefore reported "silent" for every healthy stage from
# its very first poll, which is what refuted the consecutive-poll item: no count
# can separate a normal resume from a stall when the signal never moves at all.
transcript_path() {
  # The assignments are on separate lines ON PURPOSE. `local a="$1" b="$a"` is a
  # trap: the builtin's words are all expanded before `local` runs, so `$a` is
  # read from the OUTER scope — unset here, which under `set -u` aborts the
  # function. It aborted quietly through a caller's `|| printf ''`, and the
  # visible symptom was that every healthy stage looked permanently silent.
  local stage="$1"
  local cachef uuid p cfg
  cachef="$RUN_DIR/$stage.transcript"
  if [ -f "$cachef" ]; then p=$(cat "$cachef"); [ -f "$p" ] && { printf '%s' "$p"; return 0; }; fi
  # The attempt number is READ BACK FROM THE PIN rather than recomputed. This
  # function derives the session uuid, and a second count of the same thing is
  # how the uuid and the stream path came from two different attempts.
  #
  # A RESUMED ATTEMPT WRITES INTO THE SESSION IT RESUMED, not into the one its
  # attempt number derives, so `stage_spawn` records that id in `<stage>.session`
  # and it wins here. Without it the progress oracle watched a file that never
  # existed and a healthy resumed stage fell to the limit shape.
  if [ -s "$RUN_DIR/$stage.session" ]; then
    uuid=$(sed -n '1p' "$RUN_DIR/$stage.session")
  else
    uuid=$(session_uuid "$stage" "$(stage_attempt_pinned "$stage")")
  fi
  # The resolver is called into a VARIABLE rather than inline. Inline, a refusal
  # substitutes the empty string and `find /projects` is an ordinary miss — the
  # fail-closed tier would report "no transcript" in exactly the case it exists
  # to make loud. The resolver has already named the reason on stderr.
  #
  # WITH ROUTING ON, THE ATTEMPT'S OWN DIRECTORY, NOT THE RUN'S SEAT. A routed
  # stage writes its transcript under the account it was handed, which the
  # resolver here cannot know; the launch recorded that directory beside the
  # pid. No record is no transcript — resolving instead would watch the seat's
  # tree for a file that is written somewhere else.
  if run_routed; then
    cfg=$(stage_config_dir_of "$stage") || return 1
  else
    cfg=$(resolve_account) || return 1
  fi
  p=$(find "$cfg/projects" -name "$uuid.jsonl" 2>/dev/null | sed -n '1p')
  [ -n "$p" ] || return 1
  printf '%s\n' "$p" > "$cachef"
  printf '%s' "$p"
}

# --- compaction window: what a driver-spawned stage runs under ---------------
#
# The driver does not source the gate, so the gate's reading of the same three
# settings layers is spelled again here, same grammar and same order: the run's
# per-kind settings file, the stage cwd's `.claude/settings.local.json` then
# `.claude/settings.json`, the lane's `settings.json`. There is no argv layer on
# this path — the driver injects no window — so a driver row can never say
# `(argv)`. The value is written to `<stage>.window` beside the pid record, and
# read back onto the `stage-result` row; a row for a stage that was never
# spawned reads `(미상)`. The record has four lines: 1 the window, 2 the lane in
# tilde form, 3 the effort the launch put on the argv, 4 the routed account,
# which only a routed launch writes. A launch that writes line 4 fills line 3
# first — an account on line 3 would be read as the effort — so the gate's
# unrouted launch keeps its two lines and its routed launch writes all four.
lane_label_of() {
  # lane_label_of <config-dir> — `$HOME` prefix as `~`, anything else as is.
  local d="${1%/}"
  case "$d" in
    "${HOME:-/nonexistent}") printf '~' ;;
    "${HOME:-/nonexistent}"/*) printf '~%s' "${d#"$HOME"}" ;;
    *) printf '%s' "$d" ;;
  esac
}

stage_window_layer() {
  # stage_window_layer <settings-file> — `<enabled>\t<window>` for one layer,
  # nothing for a missing file, return 1 when the file exists and cannot be
  # read (no jq, or the JSON refuses to parse). `has(…)` rather than `//`: a
  # `false` on the right of `//` reads as absent, and an explicit "disabled"
  # is the value this layer must not lose.
  local f="$1" out
  [ -f "$f" ] || return 0
  command -v jq >/dev/null 2>&1 || return 1
  out=$(jq -r '[(if has("autoCompactEnabled") then .autoCompactEnabled | tostring else "" end), (if has("autoCompactWindow") then .autoCompactWindow | tostring else "" end)] | join("\t")' "$f" 2>/dev/null) || return 1
  printf '%s\n' "$out"
}

stage_window_read() {
  # stage_window_read <settings-file> <project-dir> <config-dir>
  # `-` | `(꺼짐)` | `(미상)` | `<정수>(런설정|프로젝트|레인)`. The same per-key
  # merge as the gate's `gate_autocompact_effective`, minus the injected-flag
  # layer the driver does not have:
  # `autoCompactEnabled` comes from the highest layer that defines it and the
  # window from the highest layer holding a plain integer, each on its own, so
  # a layer that only disables does not hide a window below it and vice
  # versa. All layers are read first; an unreadable file anywhere is `(미상)`.
  # A window that is not a plain integer means "this layer sets none".
  local settings="$1" proj="$2" cfg="${3%/}"
  local f tok reading layer_enabled layer_window
  local enabled="" window="" window_tok=""
  for tok in 런설정 프로젝트로컬 프로젝트 레인; do
    case "$tok" in
      런설정) f="$settings" ;;
      프로젝트로컬) f="$proj/.claude/settings.local.json"; tok=프로젝트 ;;
      프로젝트) f="$proj/.claude/settings.json" ;;
      레인) f="$cfg/settings.json" ;;
    esac
    [ -n "$f" ] || continue
    reading=$(stage_window_layer "$f") || { printf '(미상)'; return 0; }
    [ -n "$reading" ] || continue
    layer_enabled="${reading%%	*}"
    layer_window="${reading#*	}"
    [ -n "$enabled" ] || enabled="$layer_enabled"
    if [ -z "$window_tok" ]; then
      case "$layer_window" in
        ''|*[!0-9]*) : ;;
        *) window="$layer_window"; window_tok="$tok" ;;
      esac
    fi
  done
  if [ "$enabled" = "false" ]; then
    printf '(꺼짐)'
    return 0
  fi
  if [ -n "$window_tok" ]; then
    printf '%s(%s)' "$window" "$window_tok"
    return 0
  fi
  printf '%s' '-'
}

stage_window_of() {
  # stage_window_of <stage-id> — line 1 of `<stage>.window`, or `(미상)`.
  local f="$RUN_DIR/$1.window" v=""
  [ -f "$f" ] && v=$(sed -n '1p' "$f" 2>/dev/null || true)
  printf '%s' "${v:-(미상)}"
}

stage_lane_of() {
  # stage_lane_of <stage-id> — line 2 of `<stage>.window`, or the lane this
  # driver resolves now. `|| true` on the resolver: a refusal here must not
  # stop a row from being written, so the lane falls to the default label.
  local f="$RUN_DIR/$1.window" v="" cfg
  [ -f "$f" ] && v=$(sed -n '2p' "$f" 2>/dev/null || true)
  if [ -z "$v" ]; then
    cfg=$(resolve_account 2>/dev/null || true)
    v=$(lane_label_of "${cfg:-$HOME/.claude}")
  fi
  printf '%s' "$v"
}

stage_account_of() {
  # stage_account_of <stage-id> — the `계정` of this stage's `stage-result` row,
  # read from line 4 of `<stage>.window` — the line after the effort — the
  # inventory id the launch ran under. Line 3 is the effort's
  # (`stage_effort_rec_of`), which the driver's launch already writes, so an
  # account there would put the effort on every driver row as `계정=`.
  #
  # FOUR STATES, AND ONE OF THEM IS SILENCE. No fourth line → nothing, and the
  # caller puts no `계정=` on the row at all: that is every row written before
  # routing, byte for byte. `-` → `-`, a seat. An id the account rule accepts →
  # that id. Anything else → `(미상)`, and the row is still written — losing a
  # terminal row loses what `--resume` admission and settlement dedup read.
  #
  # NOT `stage_lane_of`'s fallback. A missing line is a missing field, never a
  # reason to resolve again now: the account a stage ran under is a fact about
  # its launch, and today's resolver answers a different question.
  local f="${RUN_DIR:-}/$1.window" v=""
  [ -f "$f" ] || return 0
  v=$(awk 'NR == 4 { printf "L%s", $0; exit }' "$f" 2>/dev/null || true)
  [ -n "$v" ] || return 0
  v="${v#L}"
  if [ "$v" = "-" ]; then
    printf '%s' '-'
  elif run_ledger_account_ok "$v"; then
    printf '%s' "$v"
  else
    printf '%s' '(미상)'
  fi
}

stage_config_dir_of() {
  # stage_config_dir_of <stage-id> — the config directory a routed launch handed
  # this stage, line 1 of `<stage>.config-dir`. Return 1 when there is no
  # record: an unrouted launch writes none, and a reader that resolved the seat
  # instead would look in a tree the stage never wrote to.
  local f="${RUN_DIR:-}/$1.config-dir" v
  [ -s "$f" ] || return 1
  v=$(sed -n '1p' "$f")
  [ -n "$v" ] || return 1
  printf '%s' "$v"
}

# --- stage kind: which settings variant a driver-spawned id runs under --------
#
# THE ID'S HEAD IS READ FIRST, because the head is the driver's own key and the
# rest of the id is free text. `S1'` ids splice in a finding's path and `S4`/`S5`
# ids splice in a segment name, so a substring match sent a reconverge on
# `plugins/cc-cmds/skills/design/…` to `design` and an implement stage of a
# segment named `review-fix` to `review`. The head is the part before the first
# `:`, then before the first `.` (so `S4:seg:1.retry` and `S1design.retry` keep
# their kind). An id whose head is not in the table falls to the substring match
# this function replaced, unchanged, and to `generic` when that matches nothing
# either — so an id outside the table behaves as it did before.
stage_kind_of() {
  local k
  stage_kind_of_into k "${1:-}"
  printf '%s' "$k"
}

stage_kind_of_into() {
  # stage_kind_of_into <out-var> <stage id> — `stage_kind_of`, assigned instead
  # of printed.
  local __sko_stage="$2" __sko_head __sko_k
  __sko_head="${__sko_stage%%:*}"
  __sko_head="${__sko_head%%.*}"
  case "$__sko_head" in
    S1design) __sko_k='design' ;;
    S2)       __sko_k='audit' ;;
    S2split)  __sko_k='split' ;;
    S2V)      __sko_k='visual' ;;
    S2P)      __sko_k='visual-publish' ;;
    S4)       __sko_k='implement' ;;
    S5|S5R)   __sko_k='review' ;;
    S5F)      __sko_k='lead-fix' ;;
    "S1'"|S0R|S2R) __sko_k='reconverge' ;;
    *)
      case "$__sko_stage" in
        *split*)                __sko_k='split' ;;
        *design-audit*|*audit*) __sko_k='audit' ;;
        *reconverge*)           __sko_k='reconverge' ;;
        *visual*)               __sko_k='visual' ;;
        *design*)               __sko_k='design' ;;
        *implement*)            __sko_k='implement' ;;
        *review*)               __sko_k='review' ;;
        *)                      __sko_k='generic' ;;
      esac ;;
  esac
  printf -v "$1" '%s' "$__sko_k"
}

# --- effort and model: what every stage, shift and judgment call is launched at
#
# ONE TABLE, READ BY BOTH LAUNCHERS. The gate sources this file, so the router's
# stages, the shift successor and the driver's own spawns all come through these
# functions; a copy in the gate would let one kind run at two efforts depending
# on who launched it. Design, reconverge and audit get `high`; every other kind,
# the three judgment calls among them, gets `medium`. The model is `opus` for
# every kind but the shift and the run-end attention seat — the family alias,
# so the harness resolves it to the current Opus. The shift gets `sonnet` unless
# `CC_ORCH_SHIFT_MODEL` names `sonnet` or `opus`; any other value of that switch
# is ignored, and no other kind reads it. The attention seat
# (`attention-review`) always gets `sonnet`: it re-reads what the `opus` stages
# decided, so it is a different model from the one whose work it reads.
#
# Two switches, each dropping only its own half. `CC_ORCH_STAGE_EFFORT=off`
# drops `--effort`; `CC_ORCH_STAGE_EFFORT=<kind>:<level>[,…]` overrides the
# listed kinds, with the level taken only from the closed set the CLI accepts
# (anything else is ignored, not passed through). `CC_ORCH_STAGE_MODEL=off`
# drops `--model` for every kind, the shift included; any other value is
# ignored, because a per-kind model for the stages is not a setting this table
# offers.
#
# The prompt cache lifetime is one value for every kind, the shift and the
# judgment calls included: `5m`, unless `CC_ORCH_PROMPT_CACHE_TTL` names `1h`,
# or `auto` to leave it to the CLI's own rule. Any other value is ignored.
#
# `CC_ORCH_CACHE_KEEPALIVE=off` drops the marker that lets an implementation or
# lead-fix lead be woken while it waits, so that its cache stays alive
# (`hooks/stage-cache-keepalive.sh`). Any other value leaves it on.
stage_effort_of() {
  # stage_effort_of <kind> — the level, or nothing when the switch is off.
  local kind="$1" sw="${CC_ORCH_STAGE_EFFORT:-}" v rest item
  if [ "$sw" = "off" ]; then
    return 0
  fi
  case "$kind" in
    design|reconverge|audit) v=high ;;
    *)                       v=medium ;;
  esac
  rest="$sw"
  while [ -n "$rest" ]; do
    item="${rest%%,*}"
    case "$rest" in
      *,*) rest="${rest#*,}" ;;
      *)   rest="" ;;
    esac
    case "$item" in
      "$kind:low"|"$kind:medium"|"$kind:high"|"$kind:xhigh"|"$kind:max") v="${item#*:}" ;;
    esac
  done
  printf '%s' "$v"
}

stage_model_of() {
  # stage_model_of <kind> — `sonnet` or `opus` for the shift, `sonnet` for the
  # attention seat, `opus` for every other kind, or nothing when the switch is
  # off.
  if [ "${CC_ORCH_STAGE_MODEL:-}" = "off" ]; then
    return 0
  fi
  if [ "${1:-}" = "attention-review" ]; then
    printf 'sonnet'
    return 0
  fi
  if [ "${1:-}" = "shift" ]; then
    case "${CC_ORCH_SHIFT_MODEL:-}" in
      sonnet|opus) printf '%s' "$CC_ORCH_SHIFT_MODEL" ;;
      *)           printf 'sonnet' ;;
    esac
    return 0
  fi
  # One dispatch carrying out a person's `큰 문맥으로 재파견` answer to a size
  # record runs on the large-context window; the gate sets the switch in that
  # act's own process only, so no other dispatch inherits it — save a
  # re-attachment of that same session, or the new session an account move
  # starts in its place, which the gate finds through the session's
  # large-context record.
  if [ "${CC_ORCH_LARGE_CONTEXT_ONCE:-}" = "1" ]; then
    printf 'opus[1m]'
    return 0
  fi
  printf 'opus'
}

stage_launch_flags() {
  # stage_launch_flags <kind> — `--effort <level> --model <model>`, each half
  # dropped by its own switch. Spliced unquoted: both values are closed-set
  # tokens, never read off disk.
  local e m out=""
  e=$(stage_effort_of "$1")
  m=$(stage_model_of "$1")
  [ -z "$e" ] || out="--effort $e"
  [ -z "$m" ] || out="${out:+$out }--model $m"
  printf '%s' "$out"
}

stage_cache_ttl_of() {
  # stage_cache_ttl_of — the main conversation's prompt cache lifetime to hand
  # the CLI: `5m` when the switch is unset, empty or `5m`, `1h` for `1h`, and
  # nothing for `auto`. Any other value is ignored and reads as `5m`. There is
  # no kind argument: every kind runs at the same lifetime.
  case "${CC_ORCH_PROMPT_CACHE_TTL:-}" in
    1h)   printf '1h' ;;
    auto) : ;;
    *)    printf '5m' ;;
  esac
}

stage_cache_ttl_env() {
  # stage_cache_ttl_env — exports `CLAUDE_CODE_PROMPT_CACHE_TTL` with the value
  # above, or unsets it when there is none. Always returns 0.
  #
  # THE UNSET HALF IS WHAT MAKES `auto` TRUE. The launching process may have
  # inherited the variable — a gate called from inside a stage carries that
  # stage's `5m` — and leaving it in place would launch at the inherited value
  # instead of the CLI's own rule. Call it only inside a process or subshell
  # that exists to launch the CLI, so the caller's environment stays as it was.
  local v
  v=$(stage_cache_ttl_of)
  if [ -n "$v" ]; then
    export CLAUDE_CODE_PROMPT_CACHE_TTL="$v"
  else
    unset CLAUDE_CODE_PROMPT_CACHE_TTL
  fi
  return 0
}

stage_cache_keepalive_env() {
  # stage_cache_keepalive_env <kind> — exports the marker the keepalive hook
  # reads and the CLI's cap on turns `Stop` hooks continue in a row, for
  # `implement` and `lead-fix`; unsets both for every other kind and under
  # `CC_ORCH_CACHE_KEEPALIVE=off`. Always returns 0.
  #
  # THE CAP GOES WITH THE MARKER. The CLI ignores the ninth wake in a row by
  # default, about 37 minutes into a wait; 31 lets the hook's own cap of 30
  # come first. No other `Stop` hook of this plugin ends with 2 in a stage.
  #
  # UNSETTING MATTERS as it does above: a shift or a judgment call launched
  # from inside an implementation stage inherits both. The same rule holds for
  # where to call it: only inside a process that exists to launch the CLI.
  case "${1:-}:${CC_ORCH_CACHE_KEEPALIVE:-}" in
    implement:off|lead-fix:off)
      unset CC_PIPELINE_CACHE_KEEPALIVE CLAUDE_CODE_STOP_HOOK_BLOCK_CAP ;;
    implement:*|lead-fix:*)
      export CC_PIPELINE_CACHE_KEEPALIVE=1 CLAUDE_CODE_STOP_HOOK_BLOCK_CAP=31 ;;
    *)
      unset CC_PIPELINE_CACHE_KEEPALIVE CLAUDE_CODE_STOP_HOOK_BLOCK_CAP ;;
  esac
  return 0
}

stage_served_model_of() {
  # stage_served_model_of <stream> — the model the stream's first system/init
  # frame names, with the context suffix (`[1m]`) removed, or `(미상)`.
  #
  # THE INIT FRAME, NOT THE TERMINAL `modelUsage`. The result line counts every
  # model the session touched, and a team member on another model can outspend
  # the lead, so "the key with the most tokens" names the wrong one. The init
  # frame is the lead's own model and is written before any work.
  local f="$1" m=""
  if [ -f "$f" ] && command -v jq >/dev/null 2>&1; then
    m=$( { grep -m1 '"subtype":"init"' "$f" 2>/dev/null || true; } \
         | jq -r 'select(.type == "system") | .model // empty' 2>/dev/null || true)
  fi
  m="${m%%\[*}"
  printf '%s' "${m:-(미상)}"
}

stage_effort_rec_of() {
  # stage_effort_rec_of <stage-id> — line 3 of `<stage>.window`, the effort the
  # spawn put on the argv (`-` under the switch), or `(미상)`.
  local f="$RUN_DIR/$1.window" v=""
  [ -f "$f" ] && v=$(sed -n '3p' "$f" 2>/dev/null || true)
  printf '%s' "${v:-(미상)}"
}

stage_spawn() {
  # stage_spawn <stage-id> <cwd> <prompt> [extra-cli-args...] — returns at once.
  # Spawn and collect are separate so the driver can hold a stage open while it
  # does something else with it — the stall path polls a live stage rather than
  # blocking on it. The
  # liveness oracle for those is `kill -0` on the recorded pid, not `wait -n`:
  # that builtin does not exist on the interpreter floor, and the polling form
  # is the oracle the resume table already specifies, so using it here avoids a
  # second, divergent liveness path.
  local stage="$1" cwd="$2" prompt="$3"; shift 3
  local cfg out err pid pgid attempt env why
  # The dispatch prompt a re-attaching caller names for a migration GRANT, read
  # once and taken out of the environment: a prefix assignment is exported, and
  # neither the router's calls nor the launched stage are to inherit it.
  local resume_dispatch="${STAGE_RESUME_DISPATCH:-}"
  unset STAGE_RESUME_DISPATCH
  # THE GUARD RECORD IS CHECKED BEFORE THE ROUTER IS ASKED. A routed record with
  # no regular baseline would ask a router that has nothing to route on; the
  # launch is declined and the caller parks this stage.
  STAGE_SPAWN_PARK_REASON=""
  STAGE_SPAWN_PARK_UNTIL=""; STAGE_SPAWN_PARK_RECOVERY=""; STAGE_SPAWN_ALREADY_PARKED=0
  if ! why=$(routing_guard_check); then
    warn "$stage: $why — 띄우지 않습니다"
    STAGE_SPAWN_PARK_REASON="$why"
    return "$STAGE_SPAWN_PARK_RC"
  fi
  # THE DESIGN DOCUMENT'S SIZE IS CHECKED AFTER THE ROUTING GUARD AND BEFORE THE
  # LEASE, for the audit, every re-convergence and the implementation. A
  # re-attachment (`STAGE_RESUME` set) continues a session that already read the
  # document and is only measured; a migration that turns it into a new session
  # is checked again after the lease, below. A block pins the attempt, writes
  # its halt record and `stage-result` row, and returns the park code with the
  # reason set, so every caller's `park_router` writes the park row it already
  # writes.
  local dsk dsz=""
  dsk=$(doc_size_kind_of "$stage")
  if [ -n "$dsk" ] && [ -n "${DOC:-}" ]; then
    if [ -z "${STAGE_RESUME:-}" ]; then
      doc_size_spawn_gate "$stage" "$dsk" 0 || return "$STAGE_SPAWN_PARK_RC"
      dsz=$DOC_SIZE_LAST
    else
      dsz=$(doc_size_measure "$dsk" "$DOC")
    fi
  fi
  # A stage is never launched on an unresolved lane. The resolver refuses only
  # when a recorded path is broken rather than absent, and launching anyway
  # would put this stage on whichever lane the empty string happens to name.
  # The router calls that resolver exactly once and, dormant, hands its answer
  # back unchanged as the envelope's directory.
  #
  # `out` is NOT assigned here. It is derived from the pinned attempt further
  # down, and assigning it from an unpinned path first would leave two spellings
  # of the same log in one dispatch.
  local routed=0 lineage="" nonce="" acct="-" minted=0 bind="" lrc
  if run_routed; then
    routed=1
    spawn_route_grant "$stage" || return $?
    env=$SPAWN_ENV; lineage=$SPAWN_LINEAGE; nonce=$SPAWN_NONCE; acct=$SPAWN_ACCOUNT
    minted=$SPAWN_MINTED; bind=$SPAWN_BIND
    cfg=$(printf '%s' "$env" | jq -j '.config_dir')
  else
    env=$(route_resolve '{}') || die "계정 리졸버가 정지했습니다 — $stage 를 띄우지 않습니다"
    cfg=$(printf '%s' "$env" | jq -j '.config_dir')
  fi

  [ -n "$CLI_BIN" ] || {
    warn "CLI 바이너리를 찾지 못했습니다"
    [ "$routed" = "0" ] || spawn_lease_drop "$stage" "$minted"
    return 127
  }
  # All four are verdicts about the PREVIOUS holder of this id; a re-spawn
  # under the same id must not inherit any of them.
  #
  # THE BACKOFF ACCUMULATOR IS CLEARED HERE BECAUSE THE ONE-RUNG GUARANTEE IS A
  # PROPERTY OF A DISPATCH, NOT OF A STAGE ID. `backoff_served` reads the file's
  # presence as "this stage has already sat out a rung", and the limit-shape arm
  # consults it on its FIRST observation — so a dispatch that inherits the file
  # reaps at once, which is exactly the live-stage kill the rung exists to
  # prevent. Every teardown path did call `backoff_reset`, and relying on that
  # was the defect: the guarantee then held only as long as every future exit
  # remembered to reset, and one already did not — the non-idempotent branch
  # parks the stage and hands it to `human_reconcile` with the accumulator still
  # on disk. Clearing at spawn makes the guarantee hold by construction, so a
  # teardown that forgets costs nothing.
  #
  # `.window` goes with `.rc`, not with `.pid`: the `stage-result` row is written
  # after `stage_collect` has removed the pid record, so the window record must
  # outlive collection and is replaced here, at the next spawn of the same stage.
  #
  # `.org-reattach` is the previous attempt's re-attachment comparison; a fresh
  # session must not carry it onto its own row.
  rm -f "$RUN_DIR/$stage.rc" "$RUN_DIR/$stage.window" "$RUN_DIR/$stage.reap-cause" "$RUN_DIR/$stage.backoff" \
        "$RUN_DIR/$stage.org-reattach" "$RUN_DIR/$stage.docsize"
  # Pin this dispatch's attempt number before anything derives a path from it,
  # and READ THE PIN BACK for everything else this dispatch derives. Recomputing
  # it per derivation is how the session uuid and the stream path came from two
  # different counts of the same thing.
  attempt=$(stage_pin_attempt "$stage")
  # The transcript pointer is a per-attempt fact too. Cached by path and returned
  # whenever the file exists, it would have handed this attempt the previous
  # one's transcript — the progress oracle then watches a file that stopped
  # growing when the earlier attempt ended.
  rm -f "$RUN_DIR/$stage.transcript"
  out=$(stage_log_path "$stage")
  err="${out%.json}.err"

  # The settings variant is chosen by stage KIND, and an unrecognized stage id
  # falls to `generic` rather than to "no settings" — the whole point of the
  # wrapper's hard stop is that there is no such thing as a stage launched
  # without them.
  local plugin_dir stage_settings kind
  plugin_dir=$(cd "$ORCH_DIR/.." && pwd)
  kind=$(stage_kind_of "$stage")
  stage_settings="$RUN_DIR/settings/$kind.json"
  # A kind with no variant of its own — the lead fix — runs under `generic`,
  # the gate's rule for a kind outside its variant list.
  [ -f "$stage_settings" ] || stage_settings="$RUN_DIR/settings/generic.json"
  if [ ! -f "$stage_settings" ]; then
    warn "스테이지 설정이 없습니다: $stage_settings — 게이트가 런 개시 시 만듭니다"
    [ "$routed" = "0" ] || spawn_lease_drop "$stage" "$minted"
    return 78
  fi
  # AN EXHAUSTED RESUME MOVED TO ANOTHER ACCOUNT (`resume-migrated` with
  # `fresh`) gets a re-entry card, written by the gate's own function in a
  # child shell before the `stage-lease` row; the launch below exports the path
  # that function prints, and every other launch exports none. A card that
  # cannot be written is warned about and the new session starts without one:
  # this path asks with no `no_migrate`, and its prompt is the dispatch prompt
  # the caller named, which a new session can run from the start.
  local reentry_card="" cut_sid="${STAGE_RESUME:-}" exhausted_move=0
  if [ -n "$cut_sid" ] && [ "$routed" = "1" ] \
     && [ "$(printf '%s' "$env" | jq -r 'if .basis == "resume-migrated" and .fresh == true then "1" else "0" end' 2>/dev/null)" = "1" ]; then
    exhausted_move=1
    reentry_card=$(run_gate_call gate_reentry_card_write "$stage#$attempt" "$kind" "$cut_sid" \
                     "$(session_uuid "$stage" "$attempt")" "$env") || reentry_card=""
    [ -n "$reentry_card" ] \
      || warn "$stage: 계정 이관의 재진입 카드를 쓰지 못했다 — 새 세션은 카드 없이 디스패치 프롬프트로 뜬다"
  fi
  # ONE `stage-lease` ROW PER GRANT, BEFORE THE SPAWN, written by the gate's own
  # builder in a child shell so this row and the gate's are the same bytes. A
  # seat or dormant grant gets one too: with routing on, every launch says which
  # account it was handed. A refused row is no launch.
  if [ "$routed" = "1" ]; then
    lrc=0
    run_gate_call gate_stage_lease_row "$stage" "$env" "$bind" || lrc=$?
    if [ "$lrc" != "0" ]; then
      warn "$stage: stage-lease 행을 쓰지 못했다 (rc=$lrc) — 띄우지 않습니다"
      spawn_lease_drop "$stage" "$minted"
      STAGE_SPAWN_PARK_REASON="stage-lease 행 기록 거부 (rc=$lrc)"
      return "$STAGE_SPAWN_PARK_RC"
    fi
  fi
  # A MIGRATION GRANT TURNS A RE-ATTACHMENT INTO A NEW SESSION (`fresh`, the
  # resume id is dropped below), and a new session reads the document from the
  # start: that dispatch alone is checked again here, and a block hands the
  # lease back. Whether the grant is a migration is read once, here, and the
  # re-attachment drop below reads the same value.
  local env_fresh=0
  if [ "$routed" = "1" ]; then
    env_fresh=$(printf '%s' "$env" | jq -r 'if .fresh == true then "1" else "0" end' 2>/dev/null) || env_fresh=0
  fi
  if [ -n "$dsk" ] && [ -n "${DOC:-}" ] && [ -n "${STAGE_RESUME:-}" ] && [ "$env_fresh" = "1" ]; then
    if ! doc_size_spawn_gate "$stage" "$dsk" 1; then
      spawn_lease_drop "$stage" "$minted"
      return "$STAGE_SPAWN_PARK_RC"
    fi
    dsz=$DOC_SIZE_LAST
  fi
  [ -z "$dsz" ] || printf '%s\n' "$dsz" > "$RUN_DIR/$stage.docsize"

  # BOTH STREAMS ARE OPENED FOR APPEND, NEVER FOR TRUNCATION. Truncation is a
  # second, independent loss on top of an overwritten path, and it is the one
  # that fails silently: a consumer tailing this file by byte offset holds an
  # offset past the new end of file, so it reads nothing at all while the file is
  # actively growing — no error, no EOF, just an empty result forever. Measured
  # live on a stage log: 648,444 bytes down to 5,203 in ninety seconds, same
  # path, same name, and the frames in between unrecoverable. The consequence
  # reaches anything counted from these streams — a corpus that truncates is not
  # monotonic, and one class of frame was observed DROPPING from 1,008 to 989
  # while the total rose.
  #
  # Append composes with the attempt scoping rather than duplicating it: the
  # scoped path is what keeps the attempts apart, and append is what guarantees
  # size is monotonic even if two writers ever land on one path again.
  #
  # `set -m` makes the child the leader of its own process group, so the whole
  # tree is reclaimable with `kill -- -$pgid`. Without it the "group" silently
  # becomes the CALLER's, which is why the pgid is read back before it is
  # recorded rather than assumed.
  # `--session-id` is passed so the transcript is FINDABLE — that file is the
  # progress oracle, and without a caller-chosen id there is no way to locate
  # it. The value is derived rather than stored, so a restarted driver
  # re-derives the same one.
  set -m
  # The run id and the two sidecar paths are HANDED to the stage rather than
  # left for it to re-derive. Every unattended arm re-derived them from the
  # design document's key, which resolves only when the run was started from a
  # document — a manifest run put the grant at the run id and the arm looked at
  # the document slug, so the two never met and no arm could reach the file it
  # needs to write a halt record. Handing the values down removes the derivation
  # instead of duplicating it; the arms keep their re-derivation as the fallback
  # for a driver that predates these variables.
  # `--plugin-dir` and `--settings` are what close the measured hole: without the
  # first, a slash command resolves to nothing and the stage still exits 0 with
  # `subtype: "success"` and `num_turns: 0`, so the driver reads a hollow success
  # and parks for "no artifact" while the real cause goes unrecorded. Without the
  # second, the stage's hook coverage is not conditional but unconditionally
  # zero. The two hook sources COMPOSE rather than overwrite — measured — so
  # passing both keeps the plugin's existing hooks alive.
  #
  # The wrapper is what carries them, and it is the same wrapper the gate uses
  # for a skill act; a second spawn shape here would be a second place for the
  # injection to go missing.
  # THE STAGE'S BASH IS FULLY GATED, and the refusal the hook hands back names
  # these three. Without them the stage cannot run a single line: it reads the
  # instruction, has no manifest to pass, and every spelling it tries is refused
  # for a reason that is true but unfixable from inside. The five that were here
  # identify the RUN; these three identify the ACT, and the gate needs both.
  # `CC_PIPELINE_STAGE_ID` carries the ATTEMPT, because it is what the stage names
  # its halt record after — an unscoped id put every attempt's record at one path,
  # and the classifier then read the first attempt's record for the second. The
  # gate's launcher already hands down `<segment>#<attempt>`; this is the same
  # spelling, so one reader resolves both.
  # RE-ATTACH, NOT RE-RUN, when the caller has a session to continue. The wrapper
  # has taken `--resume` since it was written and nothing here reached it, so the
  # only way to bring an answer back to the stage that asked for it was a fresh
  # session that had never seen the question. `STAGE_RESUME` is caller-owned and
  # read once here; the two flags are mutually exclusive at the wrapper, so this
  # is a choice rather than an addition.
  #
  # AN ARRAY, NOT A STRING. Splicing `--resume $STAGE_RESUME` into one word and
  # letting it word-split is how a value read off disk becomes ARGUMENTS: a
  # planted stage log carrying `<uuid> --settings /evil.json` would append a
  # second `--settings`, the harness takes the last one, and the re-attached
  # stage runs without the gate hook. `"${id_flag[@]}"` cannot do that whatever
  # the value holds. `stage_session_id_strict` checks the shape as well, and both
  # are kept on purpose — see its note.
  local -a id_flag
  # A MIGRATION GRANT (`fresh: true`) names another account's directory, where
  # the bound session does not exist: the launch starts a new session. The
  # prompt a re-attachment carries (a continue or refusal message) means
  # nothing to a new session, so it gets the dispatch prompt the caller named
  # in STAGE_RESUME_DISPATCH, the one a new process of the same dispatch runs.
  local resume_id="${STAGE_RESUME:-}"
  if [ -n "$resume_id" ] && [ "$routed" = "1" ] && [ "$env_fresh" = "1" ]; then
    log "$stage: 이관 GRANT — 세션 $resume_id 을 재부착하지 않고 새 세션으로 띄운다"
    resume_id=""
    # The caller's dispatch prompt first; for an exhausted resume's move
    # without one, the prompt the cut session was itself dispatched with, as
    # the gate recorded it.
    if [ -z "$resume_dispatch" ] && [ "$exhausted_move" = "1" ] && [ -s "$RUN_DIR/dispatch-prompt/$cut_sid" ]; then
      resume_dispatch=$(cat "$RUN_DIR/dispatch-prompt/$cut_sid" 2>/dev/null && printf x) || resume_dispatch=""
      resume_dispatch=${resume_dispatch%x}
    fi
    if [ -n "$resume_dispatch" ]; then
      prompt=$resume_dispatch
      log "$stage: 이관 GRANT — 새 세션은 재부착 문장이 아니라 디스패치 프롬프트로 뜬다"
    else
      warn "$stage: 이관 GRANT 인데 호출자가 디스패치 프롬프트를 넘기지 않았다 — 받은 프롬프트로 띄운다"
    fi
  fi
  if [ -n "$resume_id" ]; then
    id_flag=(--resume "$resume_id")
    printf '%s\n' "$resume_id" > "$RUN_DIR/$stage.session"
    log "$stage: 세션 $resume_id 재부착"
    # The router has already bound this re-attachment to its account; what is
    # left to see is whether that directory has since been logged into another
    # organization. Recorded, never refused.
    reattach_org_note "$stage" "$cfg" "$resume_id"
  else
    rm -f "$RUN_DIR/$stage.session"
    id_flag=(--session-id "$(session_uuid "$stage" "$attempt")")
    # A NEW SESSION'S DISPATCH PROMPT IS KEPT by the gate's own recorder, so a
    # later move of this session to another account can start from it. Kept
    # before the target-hook paragraph below is appended: that paragraph is
    # decided again at every launch.
    run_gate_call gate_dispatch_prompt_record "$(session_uuid "$stage" "$attempt")" -p "$prompt" \
      || warn "$stage: 디스패치 프롬프트 기록을 남기지 못했다"
  fi
  # The window this launch will run under, read from the same settings file
  # and cwd the wrapper is about to be handed, and recorded before the launch so
  # the row can carry it whatever the stage does next. The effort rides the same
  # record as line 3, from the same reading the argv gets — line 4, the routed
  # account (`-` for a seat), is written only with routing on — and the flags
  # go on the fresh and the re-attached launch alike: a resumed session does
  # not keep the effort it was started with.
  #
  # WITH ROUTING ON, THE DIRECTORY THE ATTEMPT RUNS UNDER IS RECORDED TOO, for
  # the transcript readers: the stage writes its transcript under the account
  # it was handed, and nothing else in this run directory says which.
  local launch_flags effort
  effort=$(stage_effort_of "$kind")
  launch_flags=$(stage_launch_flags "$kind")
  if [ "$routed" = "1" ]; then
    printf '%s\n%s\n%s\n%s\n' "$(stage_window_read "$stage_settings" "$cwd" "$cfg")" "$(lane_label_of "$cfg")" \
      "${effort:--}" "$acct" > "$RUN_DIR/$stage.window"
    write_run_record "$RUN_DIR/$stage.config-dir" "$cfg" \
      || warn "$stage: 시도의 설정 디렉터리 기록을 쓰지 못했다 — 트랜스크립트 판독기가 찾지 못한다"
  else
    printf '%s\n%s\n%s\n' "$(stage_window_read "$stage_settings" "$cwd" "$cfg")" "$(lane_label_of "$cfg")" \
      "${effort:--}" > "$RUN_DIR/$stage.window"
  fi
  # THE TARGET-HOOK PARAGRAPH, decided at the directory the stage starts in —
  # the one the subshell below enters. The driver passes no instruction file,
  # so the paragraph rides on the prompt; it is the gate launch's text. The
  # engine is sourced in the child shell of the substitution only: this file is
  # sourced into the test harness's shell, and a top-level name of the engine
  # must not land there.
  local thp_par=""
  thp_par=$(
    . "$ORCH_DIR/../hooks/target-hook-probe.sh" 2>/dev/null || exit 0  # lint-harness-global-collisions: child-shell
    thp_rc=0
    thp_hooks=$(thp_bash_hooks "$cwd" 2>/dev/null) || thp_rc=$?
    if [ -n "$thp_hooks" ] || [ "$thp_rc" -ne 0 ]; then thp_instruction_paragraph; fi
  ) || thp_par=""
  [ -z "$thp_par" ] || prompt="$prompt

$thp_par"
  ( cd "$cwd" && stage_cache_ttl_env \
      && stage_cache_keepalive_env "$kind" \
      && { if [ -n "$reentry_card" ]; then export CC_PIPELINE_REENTRY_CARD="$reentry_card"; else unset CC_PIPELINE_REENTRY_CARD; fi; } \
      && CLAUDE_CONFIG_DIR="$cfg" CC_PIPELINE_STAGE_ID="$stage#$attempt" \
      CC_PIPELINE_RUN_ID="$RUN_ID" CC_PIPELINE_GRANT="$GRANT" \
      CC_PIPELINE_LEDGER="$LEDGER" CC_PIPELINE_RUN_DIR="$RUN_DIR" \
      CC_PIPELINE_MANIFEST="$MANIFEST" CC_PIPELINE_TARGET="$(seg_alias "$stage" 2>/dev/null || home_alias)" \
      CC_PIPELINE_SEGMENT="$stage" \
      exec nohup bash "$ORCH_DIR/stage-wrapper.sh" \
        --settings "$stage_settings" \
        --plugin-dir "$plugin_dir" \
        "${id_flag[@]}" \
        $launch_flags \
        -- -p "$prompt" "$@" \
        >> "$out" 2>> "$err" < /dev/null ) &
  pid=$!
  set +m
  # THE CHILD HOLDS THE LEASE FROM HERE, beside this driver. The window between
  # the spawn and this line is the one where a dying driver leaves the stage on
  # a lease nobody holds; it is as short as this ordering can make it. A failed
  # hold is logged and the stage runs — the grant already counted it.
  if [ -n "$nonce" ]; then
    lrc=0
    route_lease_hold "$(run_pace_root)/leases" "$RUN_ID" "$lineage" "$nonce" "$pid" >/dev/null 2>&1 || lrc=$?
    [ "$lrc" = "0" ] || log "$stage: 스테이지 pid 보유가 rc=$lrc 로 끝났다 — 스테이지는 그대로 돈다"
  fi

  pgid=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')
  # The gate's spawn leaves a start-time fingerprint and the shared liveness
  # predicate compares it whenever one is present; the driver left only the
  # group, which `set -m` makes equal to the pid, so on its own it asks whether
  # the pid's current holder leads a group rather than whether it is the process
  # we started. Written BEFORE the pid so a fingerprint left by an earlier stage
  # of the same name is never the one sitting beside a fresh pid — `stage_collect`
  # and `reap_orphan` remove the pid and the group and leave this file behind,
  # and a `*.pid` glob cannot see it once the pid file is gone. `.pgid` keeps the
  # one job only it can do: the group reclaim in `reap_orphan`.
  # THE CAPTURE IS `cc_proc_fingerprint` AND NOTHING ELSE. The locale pin
  # (`LC_ALL`, not `LC_TIME`) and the whitespace fold live in that one function
  # in `liveness.sh`; a hand-spelled copy here matched it by luck and would have
  # diverged the first time either side moved.
  cc_proc_fingerprint "$pid" > "$RUN_DIR/$stage.start"
  # Recorded BEFORE any wait, so a driver that dies mid-stage leaves a handle
  # its successor can find. All three go to the volatile directory only.
  printf '%s\n' "$pid"  > "$RUN_DIR/$stage.pid"
  printf '%s\n' "$pgid" > "$RUN_DIR/$stage.pgid"
  return 0
}

stage_alive() {
  local f="$RUN_DIR/$1.pid"
  [ -f "$f" ] || return 1
  kill -0 "$(cat "$f")" 2>/dev/null
}

stage_collect() {
  # Reap one finished stage and record its exit status.
  local stage="$1" pid rc=0
  [ -f "$RUN_DIR/$stage.pid" ] || return 0
  pid=$(cat "$RUN_DIR/$stage.pid")
  wait "$pid" || rc=$?
  rm -f "$RUN_DIR/$stage.pid" "$RUN_DIR/$stage.pgid"
  printf '%s' "$rc" > "$RUN_DIR/$stage.rc"
  return 0
}

stage_wait_all() {
  # stage_wait_all <stage-id>... — poll until every stage has ended, applying
  # the resume verdict to each so a stall is classified rather than waited out.
  local remaining="$*" s still
  while [ -n "$remaining" ]; do
    still=""
    for s in $remaining; do
      if stage_alive "$s"; then
        case "$(resume_verdict "$s")" in
          '진행중')    backoff_reset "$s" ;;
          '침묵중')    : ;;   # quiet, not yet stalled — no decision to make
          '기계가-잠') log "$s: 절전 구간 — 죽이지 않고 재관측" ;;
          '한도-형상')
            # BOTH kill paths carry the guard, and that is the whole point.
            #
            # The allowlist alone protects only the first branch. The second
            # one — the backoff cap — reaches `reap_orphan` without consulting
            # anything, and `reap_orphan` kills a process group on the strength
            # of a COMMENT ("`implement` is re-invocation idempotent"), which is
            # a comment and not a check. Guarding one branch and shipping is
            # strictly worse than shipping neither: while the backoff accumulator
            # was being discarded, that bug accidentally protected a long apply,
            # and repairing the backoff alone would have handed a live SIGKILL to
            # the first stage that went quiet for a few minutes. The accumulator
            # persists now, so what stands in that bug's place is the rung the
            # next paragraph requires.
            #
            # THE SENSOR SHORTENS THE LADDER; IT DOES NOT REMOVE IT. The shape
            # this arm reacts to is transcript silence, not a 429 — a stage
            # inside one long tool call looks exactly like a stage that hit a
            # limit. With `account_has_headroom` answering from a real sensor,
            # consulting it on the FIRST observation reaps a live stage about
            # sixty seconds after its transcript last grew, and the reap goes
            # to a stage that was doing what it was told. So headroom is
            # consulted only once the stage has already sat out at least one
            # backoff rung: `backoff_served` is true only after `backoff_wait`
            # has slept once and written the accumulator, and a `진행중` verdict
            # in between resets it. The cap branch below is unchanged.
            #
            # THE REAP LEAVES A CLASS, NOT A CRASH. Nothing runs `stage_collect`
            # for a reaped stage, so no `.rc` is written and every consumer
            # reads the absence as 1 — which `classify_termination` turned into
            # `크래시` and the crash arms re-bought the whole stage under the
            # wrong name. `reap_mark` writes the reason down before the signal
            # goes out; the classifier reads it and answers `한도-형상 회수`, and
            # the consumers dispose of that class under its own name.
            if backoff_served "$s" && kill_permitted "$s" && reclaim_has_other_account "$s"; then
              log "$s: 한도 형상이 백오프 한 단을 넘겨 지속 + 여유 계정 — 회수(reap)하고 종단 부류 「한도-형상 회수」로 남긴다; 소비자가 그 부류로 처분한다"
              reap_mark "$s" "여유 계정"
              reap_orphan "$s"; backoff_reset "$s"
              continue
            fi
            if backoff_wait "$s"; then still="$still $s"; continue; fi
            if kill_permitted "$s"; then
              warn "$s: 백오프 벽시계 상한 — 경계 멱등이므로 회수(reap)하고 종단 부류 「한도-형상 회수」로 남긴다; 소비자가 그 부류로 처분한다"
              reap_mark "$s" "백오프 상한"
              reap_orphan "$s"; backoff_reset "$s"
            else
              # No signal, at all. The stage keeps running; the run stops
              # depending on it and says so. Sending anything here is the one
              # move that can leave the outside world half-changed with nobody
              # able to say how.
              warn "$s: 백오프 벽시계 상한 — 비멱등 스테이지라 어떤 신호도 보내지 않는다"
              park "$s" act 불명 "외부 상태 불확정" "정체 상한 초과, 스테이지는 계속 돌게 두었다"
              human_reconcile "$s"
            fi
            continue
            ;;
        esac
        still="$still $s"
      else
        stage_collect "$s"; backoff_reset "$s"
      fi
    done
    remaining="$still"
    [ -n "$remaining" ] && sleep 10
  done
}

# Spawn-and-wait in one call, for the stages that have nothing to overlap with.
dispatch_stage() {
  local stage="$1"
  stage_spawn "$@" || return $?
  stage_wait_all "$stage"
  return 0
}

reap_orphan() {
  # A driver that died mid-stage leaves a stage still running — and still able
  # to commit and push. `implement` is re-invocation idempotent, so killing and
  # re-dispatching is safe.
  # The `kill -0` verdict is stamped before the pid file goes away, because the
  # pid file is the only thing `stage_alive` reads and this function destroys it.
  # Without the stamp a later caller cannot tell "the stage was already dead"
  # from "no reap ever ran here", and both reach the same first-line return.
  local stage="$1" pid pgid
  [ -f "$RUN_DIR/$stage.pid" ] || return 0
  pid=$(cat "$RUN_DIR/$stage.pid")
  pgid=$(cat "$RUN_DIR/$stage.pgid" 2>/dev/null || printf '')
  if kill -0 "$pid" 2>/dev/null; then
    log "고아 스테이지 회수: $stage pid=$pid pgid=$pgid"
    printf '%s alive\n' "$pid" > "$RUN_DIR/$stage.reaped"
    [ -n "$pgid" ] && kill -- "-$pgid" 2>/dev/null || kill "$pid" 2>/dev/null || true
  else
    printf '%s dead\n' "$pid" > "$RUN_DIR/$stage.reaped"
  fi
  rm -f "$RUN_DIR/$stage.pid" "$RUN_DIR/$stage.pgid"
}

# ---------------------------------------------------------------------------
# Artifact predicates. Not all of equal strength, and saying so is part of the
# contract: a predicate over state a stage CANNOT fabricate (a git ref, a
# remote ref, a PR number) is immune to a hollow success; a predicate over an
# artifact the stage authors is not. For a stage whose only output is a
# document, no un-fabricable predicate exists.
# ---------------------------------------------------------------------------
# `DOC_BASE` and not `BASE`: the audit sidecar sits beside the DOCUMENT, and for
# a document outside every repository those two directories differ. Reading the
# run's base reported absence for artifacts that were present.
#
# The audit report carries a skeletal-grade fence — one begin line, its field
# lines, one end line. The report holds it only when each marker line occurs
# exactly once and the begin comes first; zero, two or a reversed pair read as
# no fence, so a report a later audit appended to cannot be read for either.
readonly LIT_AUDIT_SKELETAL_BEGIN='<!-- cc-design-audit-skeletal v1 begin -->'
readonly LIT_AUDIT_SKELETAL_END='<!-- /cc-design-audit-skeletal v1 end -->'

audit_report_path() {
  # audit_report_path — the audit report beside the document: empty when the
  # run names no document.
  [ -n "$DOC_SLUG" ] || return 1
  printf '%s/docs/design-audit/%s.md' "$DOC_BASE" "$DOC_SLUG"
}

audit_skeleton_fence_body() {
  # audit_skeleton_fence_body — prints the lines between the fence's two marker
  # lines and returns 0 when the report carries exactly one pair; returns 1
  # otherwise.
  local rp
  rp=$(audit_report_path) || return 1
  [ -f "$rp" ] || return 1
  awk -v b="$LIT_AUDIT_SKELETAL_BEGIN" -v e="$LIT_AUDIT_SKELETAL_END" '
    { sub(/\r$/, "") }
    $0 == b { nb++; if (nb == 1 && ne == 0) inside = 1; next }
    $0 == e { ne++; if (inside) { inside = 0; closed = 1 }; next }
    inside  { body = body $0 "\n" }
    END     { if (nb != 1 || ne != 1 || !closed) exit 1; printf "%s", body }' "$rp"
}

audit_skeleton_fence_field() {
  # audit_skeleton_fence_field <field> — the value of the fence's
  # `**<field>**: <value>` line, or empty when the report has no single fence or
  # the fence has no such line. The gate's skeletal count and the driver's
  # reading of a report from before the run both go through here.
  local body
  body=$(audit_skeleton_fence_body) || return 0
  printf '%s\n' "$body" | awk -v k="**$1**: " 'index($0, k) == 1 { v = substr($0, length(k) + 1); sub(/[ \t]+$/, "", v); print v; exit }'
}

audit_skeleton_fence_skeletal() {
  # audit_skeleton_fence_skeletal — `골격급 수` plus `합성 요구 골격급 수` from
  # the fence, or empty when the fence is absent or either count is not a
  # number.
  local a b
  a=$(audit_skeleton_fence_field '골격급 수')
  b=$(audit_skeleton_fence_field '합성 요구 골격급 수')
  case "$a" in ''|*[!0-9]*) return 0 ;; esac
  case "$b" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s' "$(( a + b ))"
}

audit_artifact_complete() {
  # audit_artifact_complete <stream> — the audit's artifact: the terminal
  # phrase in the stage's stream, a reader report beside the document, and
  # exactly one skeletal-grade fence in the audit report. The driver's predicate
  # and the gate's classification of an audit's normal end both read this.
  [ -n "$DOC_SLUG" ] \
    && grep -qF "$LIT_AUDIT_TERMINAL" "$1" 2>/dev/null \
    && ls "$DOC_BASE/docs/design-audit/$DOC_SLUG".reader-*.md >/dev/null 2>&1 \
    && audit_skeleton_fence_body >/dev/null
}

# 감사 키당 자동 재수렴 수. An audit's key is audited once and re-audited after
# each of at most this many re-convergences; `audit_row_request` counts them
# with `audit_key_reconverge_rows`, whatever wrote them except a decision
# collection's answer.
AUDIT_SKELETAL_RECONVERGE_CAP=2

audit_key_collect_reconverge_lines() {
  # audit_key_collect_reconverge_lines <step id> <ledger> — the ledger lines,
  # each followed by a space, of the re-convergences an answer to a
  # decision-collection record opened on the key: for each record a `결정 수거`
  # row names, the first `세그먼트=- | 스테이지=<id> | 종류=reconverge` row not
  # still waiting to spawn after the record's first `중단 답` on the key, and
  # every later such row up to the key's next `종류=audit` row — the attempts
  # that carry the same re-convergence on, by `--resume` or, after a halt the
  # person answered, in a fresh session. No other re-convergence of the key
  # stands there: every other one follows an audit. The gate admits one such re-convergence
  # per record and reads it by the same rule (`gate_decision_reconverge_open`,
  # `gate_decision_reconverge_entry`). It closes the collected decisions in the
  # document and audits nothing, so the audit's key does not wait on it.
  local id="$1" lg="$2"
  [ -f "$lg" ] || return 0
  LC_ALL=C awk -v id="$id" '
    function fieldof(s, k,   i, v) {
      i = index(s, "| " k "=")
      if (i == 0) return ""
      v = substr(s, i + length("| " k "="))
      i = index(v, " |")
      if (i > 0) v = substr(v, 1, i - 1)
      sub(/[ \t\r]+$/, "", v)
      return v
    }
    index($0, "- `결정 수거` ") == 1 { r = fieldof($0, "중단 기록"); if (r != "") dc[r] = 1; next }
    index($0, "- `중단 답` ") == 1 && index($0, "| 세그먼트=" id " | 중단 기록=") > 0 {
      r = fieldof($0, "중단 기록"); if (r != "" && !(r in first)) first[r] = NR; next
    }
    index($0, "- `stage-result` ") == 1 && index($0, "세그먼트=- | 스테이지=" id " | 종류=reconverge ") > 0 \
      && index($0, "| 관측=스폰 전 대기 중") == 0 { rv[++n] = NR; next }
    index($0, "- `stage-result` ") == 1 && index($0, "세그먼트=- | 스테이지=" id " | 종류=audit ") > 0 { au[++na] = NR }
    END {
      for (r in first) {
        if (!(r in dc)) continue
        for (j = 1; j <= n; j++) if (rv[j] > first[r]) break
        if (j > n) continue
        stop = 0
        for (a = 1; a <= na; a++) if (au[a] > rv[j]) { stop = au[a]; break }
        for (m = j; m <= n; m++) if (stop == 0 || rv[m] < stop) out[rv[m]] = 1
      }
      for (l in out) printf "%s ", l
    }' "$lg"
}

audit_key_reconverge_rows() {
  # audit_key_reconverge_rows <audit step id> <ledger> — the run-scope
  # re-convergences the audit's key carries, in either writer's shape and in
  # ledger order, each prefixed with its line number: the router's
  # (`세그먼트=- | 스테이지=<id> | 종류=reconverge`) and the driver's, which
  # writes its skeletal re-convergence as `스테이지=S1'` under dispatch id `S2R`.
  # A re-convergence still waiting to spawn edited nothing and is left out, and
  # so is a size block before dispatch (`차단=파견 전`): no session started.
  # So is a decision collection's (`audit_key_collect_reconverge_lines`): it
  # closes decisions the audit already let through, so no fresh audit follows
  # it, and counting it would hold every later reader of the audit's end —
  # segment planning first — until the run ended.
  local id="$1" lg="$2" skip
  [ -f "$lg" ] || return 0
  skip=" $(audit_key_collect_reconverge_lines "$id" "$lg")"
  { grep -n -F -e "세그먼트=- | 스테이지=$id | 종류=reconverge " \
               -e "세그먼트=- | 스테이지=S1' | 파견 id=S2R | 종류=reconverge " "$lg" 2>/dev/null || true; } \
    | { grep "^[0-9]*:- \`stage-result\` " || true; } \
    | { grep -vF '| 관측=스폰 전 대기 중' || true; } \
    | { grep -vE '\| 차단=파견 전( \||$)' || true; } \
    | LC_ALL=C awk -v skip="$skip" '{ l = substr($0, 1, index($0, ":") - 1); if (index(skip, " " l " ") == 0) print }'
}

audit_row_request() {
  # audit_row_request <skeletal> <terminal class> <audit step id> — the audit
  # row's `재수렴 요청`: `예` when an audit that ended `정상 완료` counted at
  # least one skeleton-grade item and the audit's key has had fewer than
  # `AUDIT_SKELETAL_RECONVERGE_CAP` re-convergences in this run, `아니오`
  # otherwise. Once the key's re-convergences reach the cap, the skeleton-grade
  # items that remain stay in the document's open issues and the audit ends as
  # it is. Both writers of an audit row call this.
  case "$1" in ''|*[!0-9]*) printf '아니오'; return 0 ;; esac
  local n
  n=$(audit_key_reconverge_rows "$3" "${LEDGER:-}" | grep -c . || true)
  if [ "$1" -ge 1 ] && [ "$2" = '정상 완료' ] \
     && [ "${n:-0}" -lt "$AUDIT_SKELETAL_RECONVERGE_CAP" ]; then
    printf '예'
  else
    printf '아니오'
  fi
}

audit_pass_of() {
  # audit_pass_of <audit step id> — `reaudit` when this run's ledger carries a
  # re-convergence on the audit's key, `first` otherwise. The audit reads it
  # from `CC_PIPELINE_AUDIT_PASS` to fill the fence's `회차`.
  if [ -n "$(audit_key_reconverge_rows "$1" "${LEDGER:-}")" ]; then
    printf 'reaudit'
  else
    printf 'first'
  fi
}

predicate_audit()      { audit_artifact_complete "$(stage_log_path "$1")"; }
predicate_review()      { local rp="$1"; [ -f "$rp" ] && grep -qE '^- \*\*발견 요약\*\*: 🔴 P0 [0-9]+건 \| 🟠 P1 [0-9]+건 \| 🟡 P2 [0-9]+건 \| 🟢 P3 [0-9]+건' "$rp"; }

lead_fix_record_path() {
  # lead_fix_record_path <cap report> — where the lead fix writes its record and
  # the re-check reads it: the report's path with `.md` replaced by
  # `.lead-fix.md`. The review skill defines the same rule.
  printf '%s.lead-fix.md' "${1%.md}"
}

predicate_lead_fix() {
  # predicate_lead_fix <cap report> [<dispatch id>] — the lead fix's artifact:
  # its record exists and carries one `수정됨` or `수정 불가 — <사유>` line per
  # P0 and P1 item of the cap report, counted from the report's `발견 요약`. A
  # new commit is not part of it: a lead fix that could fix nothing has still
  # finished.
  local rp="$1" rec n want
  rec=$(lead_fix_record_path "$rp")
  [ -f "$rp" ] && [ -f "$rec" ] || return 1
  want=$(sed -n 's/^- \*\*발견 요약\*\*: 🔴 P0 \([0-9]*\)건 | 🟠 P1 \([0-9]*\)건 .*/\1 \2/p' "$rp" | awk 'NR == 1 { print $1 + $2 }')
  [ -n "$want" ] || return 1
  n=$(grep -cE '^- .+: (수정됨|수정 불가 — .+)$' "$rec" || true)
  [ "${n:-0}" -ge "$want" ]
}
predicate_reconverge()  { grep -qF "$LIT_RECONVERGE_TERMINAL" "$(stage_log_path "$1")" 2>/dev/null; }
# The frozen-status line the unattended design stage writes at its freeze. It is
# the document half of that stage's artifact predicate and NOTHING ELSE — in
# particular it is not a guard against designing twice. The attended `design`
# skill, `design-lite` and a conversation-written document all freeze without
# writing this line, so "no such line" describes nearly every document a person
# wrote, and reading it as "not designed yet" aimed the design arm at those.
doc_is_frozen()         { [ -n "$1" ] && [ -f "$1" ] && grep -qE '^\*\*상태\*\*: 동결됨$' "$1"; }
# The SPAWN-TIME STUB, which is the one state at the document path that carries
# nothing to lose. The design stage creates the file before it discusses
# anything — an H1 and the team's ledger comment block, no `##` section yet —
# so a stage that dies after spawning leaves behind the very file that then
# reads as "a document is already there". Measured: a design stage died on an
# API usage limit and its own stub became the reason it was never dispatched
# again, which ended the run within minutes of an error that resets by itself.
# The two axes are the stage's own target-document guard, not a second opinion:
# does the ledger block parse, and does the body carry at least one `##`
# heading. A person's document fails the first and a saved one fails the
# second, so neither is mistaken for a stub — which is what `doc_is_frozen`
# above is careful NOT to be asked here, because nearly every document a person
# wrote is unfrozen and dispatching over those is the failure it warns about.
doc_is_early_stub() {
  [ -n "$1" ] && [ -f "$1" ] \
    && grep -qF '<!-- cc-design-ledger' "$1" \
    && ! grep -qE '^## ' "$1"
}
# A stage whose only output is a document has no un-fabricable predicate (see
# the note above). Two authored facts are crossed anyway — the freeze literal in
# the stage's own stream and the frozen-status line in the document — so a stage
# that SAID it froze without writing it fails, and one that wrote it and died
# before saying so fails too.
predicate_design()      { grep -qF "$LIT_DESIGN_TERMINAL" "$(stage_log_path "$1")" 2>/dev/null && doc_is_frozen "$DOC"; }

# THE BASE SPLIT'S ARTIFACT IS THE REGISTRY, and it is crossed with the stage's
# own terminal literal for the reason the design predicate crosses two facts.
# The registry sits beside the document as `design-base/<stem>.tickets.md` and
# is written only by `base-split.py record`. It is complete when its header is
# version 1 and names the document's CURRENT whole-file digest — a registry of
# an earlier revision is not the split of this one — and every row reached its
# end state for the frozen tracker: `발행됨` for the base and every ticket and
# `걸림` for every relation when a tracker was chosen, `문서만` everywhere when
# none was. A `발행중` or `대기` row is a split still under way.
split_registry_path() {
  # split_registry_path <document path>
  printf '%s/design-base/%s.tickets.md' "$(dirname "$1")" "$(basename "$1" .md)"
}

split_registry_complete() {
  # split_registry_complete <document path> — 0 when the registry is complete.
  local doc="$1" reg sha
  [ -n "$doc" ] && [ -f "$doc" ] || return 1
  reg=$(split_registry_path "$doc")
  [ -f "$reg" ] || return 1
  sha=$(shasum -a 256 "$doc" | cut -d' ' -f1)
  awk -v sha="$sha" '
    NR == 1 {
      if (index($0, "<!-- cc-design-base-tickets v1; ") != 1) exit 1
      if (index($0, "; doc-sha256=" sha ";") == 0) exit 1
      if (index($0, "; tracker=없음;") > 0) none = 1
      else if (index($0, "; tracker=github;") > 0 || index($0, "; tracker=clickup;") > 0) none = 0
      else exit 1
      head = 1; next
    }
    $0 == "<!-- cc-design-base-tickets: end -->" { ended = 1; next }
    index($0, "- `베이스` |") == 1 || index($0, "- `티켓` |") == 1 {
      if (index($0, "- `베이스` |") == 1) base = 1
      want = none ? "| 상태=문서만 |" : "| 상태=발행됨 |"
      if (index($0, want) == 0) bad = 1
      next
    }
    index($0, "- `관계` |") == 1 {
      want = none ? "| 상태=문서만" : "| 상태=걸림"
      if (substr($0, length($0) - length(want) + 1) != want) bad = 1
      next
    }
    END { exit !(head && ended && base && !bad) }
  ' "$reg"
}

predicate_split() { grep -qF "$LIT_SPLIT_TERMINAL" "$(stage_log_path "$1")" 2>/dev/null && split_registry_complete "$DOC"; }

# THE VISUAL STAGE'S ARTIFACT IS ITS SIDECAR at `검토 통과` or `발행됨`
# (`visual_sidecar_complete`), crossed with the stage's terminal literal for the
# same reason. `발행됨` counts because a re-kicked run whose source already
# published the screens reuses that sidecar without generating it again — it
# rewrites only the record path line to this run's. The sidecar is found the way
# every visual skill and `visual-check.sh` find it: the document key is the
# path relative to the document's repository top, the slug is that key without
# `.md` with `/` spelled `-`, and the base is the repository's common git
# directory's parent, so a segment worktree and the main checkout name one file.
visual_sidecar_path() {
  # visual_sidecar_path <document path>
  local doc="$1" dir top gcd key
  [ -n "$doc" ] && [ -f "$doc" ] || return 1
  dir=$(cd "$(dirname "$doc")" && pwd -P) || return 1
  top=$(cd "$dir" && git rev-parse --show-toplevel 2>/dev/null) || return 1
  top=$(cd "$top" && pwd -P) || return 1
  key="$dir/$(basename "$doc")"
  key=${key#"$top"/}
  gcd=$(cd "$dir" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 1
  printf '%s/docs/visual/%s.md' "$(dirname "$gcd")" "$(printf '%s' "${key%.md}" | tr '/' '-')"
}

# THE DOCUMENT-LEVEL MIGRATION RECORD sits beside the sidecar, under the same
# base and slug: `<base>/docs/visual-lane/{slug}.md`. The gate writes it when a
# visual publish stage that finished moving the canvases to a migrated account
# closes, and a later run of the same document inherits that lane and account
# from it. Its head is `<!-- cc-visual-lane-doc v1; … -->` and its lines are
# `**레인**`, `**계정**` and `**출처**`.
visual_lane_doc_path() {
  # visual_lane_doc_path <document path>
  local sc
  sc=$(visual_sidecar_path "$1") || return 1
  printf '%s/visual-lane/%s' "$(dirname "$(dirname "$sc")")" "$(basename "$sc")"
}

# THE DOCUMENT'S ACCOUNT RECORD sits beside the sidecar too, under the same base
# and slug: `<base>/docs/visual-account/{slug}.md`. It names the Claude Design
# account the document's canvases belong to. `visual-config.sh` derives the same
# path the same way and reads it in its expected-account rule; the gate writes
# it, with the migrated account, when it writes the document-level migration
# record above. Its head is `<!-- cc-visual-account v1; … -->` and its lines are
# `**계정**` and `**출처**`.
visual_account_path() {
  # visual_account_path <document path>
  local sc
  sc=$(visual_sidecar_path "$1") || return 1
  printf '%s/visual-account/%s' "$(dirname "$(dirname "$sc")")" "$(basename "$sc")"
}

visual_lane_doc_field() {
  # visual_lane_doc_field <record path> <field> — the value of the record's
  # `**<field>**: ` line, the last one when there are several. 1 and nothing
  # printed when the file is absent, its head is not `cc-visual-lane-doc v1`,
  # or the line is missing or empty.
  local f="$1" line val
  [ -f "$f" ] || return 1
  case "$(head -n 1 "$f" 2>/dev/null)" in '<!-- cc-visual-lane-doc v1;'*) ;; *) return 1 ;; esac
  line=$(grep -E "^\*\*$2\*\*: " "$f" 2>/dev/null | tail -n 1) || return 1
  val=${line#"**$2**: "}
  val=$(printf '%s' "$val" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
  [ -n "$val" ] || return 1
  printf '%s\n' "$val"
}

visual_move_wait() {
  # visual_move_wait — `<account> <earlier address>` when the document's account
  # record waits for a move (`**이동**: 대기 · 이전 <address>`, written by
  # `visual-config.sh move` outside a run), read with `visual-config.sh expect
  # <doc> --move`, the helper's own rule for that record. rc 1 and nothing
  # printed when no move waits or there is no design document; rc 2 when the
  # record does not parse or the helper failed.
  local out
  [ -n "${DOC:-}" ] || return 1
  out=$(CC_PIPELINE_RUN_DIR="${RUN_DIR:-}" bash "$ORCH_DIR/visual-config.sh" expect "$DOC" --move 2>/dev/null) || return 2
  case "$out" in
    없음) return 1 ;;
    '대기 '?*' '?*) printf '%s\n' "${out#대기 }"; return 0 ;;
    *) return 2 ;;
  esac
}

visual_sidecar_reviewed() {
  # visual_sidecar_reviewed <document path> — 0 when the sidecar's state line
  # reads `검토 통과`.
  local sc
  sc=$(visual_sidecar_path "$1") || return 1
  grep -qxF '**상태**: 검토 통과' "$sc" 2>/dev/null
}

visual_sidecar_complete() {
  # visual_sidecar_complete <document path> — 0 when the sidecar's state line
  # reads `검토 통과` or `발행됨`: the states a visual stage may end on.
  local sc
  sc=$(visual_sidecar_path "$1") || return 1
  grep -qxF -e '**상태**: 검토 통과' -e '**상태**: 발행됨' "$sc" 2>/dev/null
}

visual_doc_key() {
  # visual_doc_key <document path> — the document's path below its
  # repository's top level, the key a sidecar's `owner-doc` and a confirmation
  # line name.
  local doc="$1" dir top key
  [ -n "$doc" ] && [ -f "$doc" ] || return 1
  dir=$(cd "$(dirname "$doc")" && pwd -P) || return 1
  top=$(cd "$dir" && git rev-parse --show-toplevel 2>/dev/null) || return 1
  top=$(cd "$top" && pwd -P) || return 1
  key="$dir/$(basename "$doc")"
  printf '%s' "${key#"$top"/}"
}

visual_confirm_state() {
  # visual_confirm_state <document path> — the one line `visual-check.sh
  # confirm` prints for the repository's design system.
  [ -n "${1:-}" ] && [ -f "$1" ] || return 1
  bash "$ORCH_DIR/visual-check.sh" confirm "$1" 2>/dev/null
}

visual_run_state() {
  # visual_run_state <document path> — the seven lines `visual-check.sh
  # run-state` prints for this run: the plan's `S2P`, the latest
  # `디자인-시스템-판정` and `시각-판정` records and a person's last answer to
  # each, the revision count and the confirmation state. The gate, the driver
  # and both visual stages read the design system phase through that one
  # subcommand.
  [ -n "${1:-}" ] && [ -f "$1" ] && [ -n "${RUN_DIR:-}" ] || return 1
  bash "$ORCH_DIR/visual-check.sh" run-state "$1" --run-dir "$RUN_DIR" \
    --ledger "${LEDGER:-}" --manifest "${MANIFEST:-}" 2>/dev/null
}

visual_run_state_field() {
  # visual_run_state_field <document path> <line label> — the value after the
  # label on that line of `visual_run_state`, `없음` included.
  local st
  st=$(visual_run_state "$1") || return 1
  printf '%s\n' "$st" | awk -v k="$2 " 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }'
}

visual_confirm_waiting() {
  # visual_confirm_waiting <document path> — 0 when the design system waits
  # for a person: the confirmation line is a waiting line, whatever document
  # it names, or it is malformed. The one test every consumer applies.
  local st
  st=$(visual_confirm_state "$1") || return 1
  case "$st" in
    '확인 대기 — 문서 '*|'확인 형식 오류') return 0 ;;
  esac
  return 1
}

visual_confirm_approved_here() {
  # visual_confirm_approved_here <document path> — 0 when the confirmation
  # line is a person's approval naming this document, compared as the whole
  # line, never split on its dashes.
  local st key
  key=$(visual_doc_key "$1") || return 1
  st=$(visual_confirm_state "$1") || return 1
  [ "$st" = "사람 승인 — 문서 ${key}" ]
}

visual_system_unpinned() {
  # visual_system_unpinned <document path> — 0 when this document's sidecar is
  # absent, or its `**디자인 시스템 sha256**` equals neither the normalized
  # digest nor the whole-file hash of the current system.md: the screens, if
  # any, were made on another palette. A sidecar with no such line reads as
  # unpinned on purpose: nothing ties its screens to the current palette, and
  # every caller asks this only after a person's design system approval whose
  # provenance stands, where generating the screens again is the safe answer.
  local sc base sys want norm full
  sc=$(visual_sidecar_path "$1") || return 1
  [ -f "$sc" ] || return 0
  base=${sc%/docs/visual/*}
  sys="$base/docs/visual-system/system.md"
  want=$(awk -v k='**디자인 시스템 sha256**:' '/^### / { exit } index($0, k) == 1 { v = substr($0, length(k) + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", v); print v; exit }' "$sc")
  [ -f "$sys" ] || { [ "$want" != '(없음)' ]; return; }
  norm=$(bash "$ORCH_DIR/visual-check.sh" system "$1" 2>/dev/null) || return 1
  full=$(shasum -a 256 "$sys" 2>/dev/null | awk '{print $1}')
  [ "$want" != "$norm" ] && [ "$want" != "$full" ]
}

visual_generate_artifact_complete() {
  # visual_generate_artifact_complete <stream file> — the visual stage produced
  # what it owes: its screen terminal literal is in the stream and the sidecar
  # is `검토 통과` or `발행됨`, or its design system terminal literal is there
  # and the design system waits for a person (`visual_confirm_waiting`). The
  # driver's `predicate_visual` and the gate's stage predicate both call this.
  if grep -qF "$LIT_VISUAL_TERMINAL" "$1" 2>/dev/null && visual_sidecar_complete "${DOC:-}"; then
    return 0
  fi
  grep -qF "$LIT_VISUAL_DS_TERMINAL" "$1" 2>/dev/null && visual_confirm_waiting "${DOC:-}"
}

predicate_visual() { visual_generate_artifact_complete "$(stage_log_path "$1")"; }

visual_row_pieces() {
  # visual_row_pieces <kind> <stream file> <piece>... — the pieces of a
  # `stage-result` row in VISUAL_ROW_PIECES, as given, plus on a visual
  # generate stage's row (`<kind>` is `visual`) the `시각 종단` piece right
  # before `종단 부류`. Every writer of such a row (the gate's two and the
  # driver's `visual_arm`) builds it here, so the value and its place in the
  # row are decided once. The value is `디자인 시스템` when the stream carries
  # the design system terminal literal and the design system waits for a person
  # (`visual_confirm_waiting`), `화면` otherwise: the literal alone is not the
  # stage's state. A `시각 종단` piece a caller passes is dropped, never
  # written. The same-run re-dispatch rule reads the field; a row written
  # before it existed reads as `화면`.
  local kind="$1" out="$2" p vend='' placed=0
  shift 2
  VISUAL_ROW_PIECES=()
  if [ "$kind" = "visual" ]; then
    if grep -qF "$LIT_VISUAL_DS_TERMINAL" "$out" 2>/dev/null && visual_confirm_waiting "${DOC:-}"; then
      vend='디자인 시스템'
    else
      vend='화면'
    fi
  fi
  for p in "$@"; do
    case "$p" in '시각 종단='*) continue ;; esac
    if [ -n "$vend" ] && [ "$placed" = 0 ]; then
      case "$p" in '종단 부류='*) VISUAL_ROW_PIECES+=("시각 종단=$vend"); placed=1 ;; esac
    fi
    VISUAL_ROW_PIECES+=("$p")
  done
  if [ -n "$vend" ] && [ "$placed" = 0 ]; then VISUAL_ROW_PIECES+=("시각 종단=$vend"); fi
  return 0
}

visual_row_end() {
  # visual_row_end <row> — the `시각 종단` value of a `stage-result` row, and
  # `화면` for a row without the field.
  local v
  v=$(printf '%s' "$1" | tr '|' '\n' | sed -n 's/^ *시각 종단=//p' | sed 's/[[:space:]]*$//' | tail -1)
  printf '%s' "${v:-화면}"
}

visual_sidecar_published() {
  # visual_sidecar_published <document path> — 0 when the sidecar's state line
  # reads `발행됨`.
  local sc
  sc=$(visual_sidecar_path "$1") || return 1
  grep -qxF '**상태**: 발행됨' "$sc" 2>/dev/null
}

visual_publish_artifact_complete() {
  # visual_publish_artifact_complete <stream file> — the publish stage produced
  # what it owes: its terminal literal is in the stream, and either the sidecar
  # reads `발행됨` or a person declined at one of the stage's halts (`거부` to
  # a `시각-판정`, `발행하지 않음` to a `발행-실패`), which ends the stage with
  # nothing left to publish. The decline is the refusal that still stands
  # (`visual_publish_standing_refusal`): a `거부` the person later replaced
  # with a `승인` is not one. A `거부` to a `디자인-시스템-판정` is such a
  # decline too. The design system phase ends the stage as well: the
  # confirmation line is a person's approval naming this document, a person's
  # `승인` to the run's `디자인-시스템-판정` record stands behind it
  # (`visual_ds_confirm_provenance`), and this document's sidecar is absent or
  # pins another palette (`visual_system_unpinned`), so the screens are the
  # re-dispatched visual stage's work.
  grep -qF "$LIT_VISUAL_PUBLISH_TERMINAL" "$1" 2>/dev/null || return 1
  visual_sidecar_published "${DOC:-}" && return 0
  visual_publish_standing_refusal >/dev/null && return 0
  visual_confirm_approved_here "${DOC:-}" \
    && visual_ds_confirm_provenance "${DOC:-}" >/dev/null \
    && visual_system_unpinned "${DOC:-}"
}

predicate_implement_share() {
  # predicate_implement_share <branch> <pre_head> <segment> [<dispatch id>]
  # The implement predicate, and on process B also an empty residual share
  # (`residual_share_missing`). What a continued attempt is judged by. Process
  # B is judged here, per attempt (`segment_process_b`), and not handed in: the
  # attempt that emits the plan is process A and the continuation after it is
  # process B, inside one cycle.
  #
  # The missing headings of THIS attempt are left in CONTINUE_MISSING (empty
  # when nothing was asked or nothing is missing). `continue_or_park` builds the
  # next message from them and the S4 caller picks the cap cause from them: on
  # this driver process B is entered as a continuation of process A, whose own
  # unmet text says there is no commit, so the first attempt's reading names
  # neither the headings nor the cause.
  #
  # On process A the open decisions of the segment are asked instead
  # (`unresolved_closure_pending`): a process A attempt that committed over one
  # did not finish, and its headings are left in CONTINUE_UNCLOSED for the next
  # message and the cap cause.
  CONTINUE_MISSING=""
  CONTINUE_UNCLOSED=""
  if ! segment_process_b "$3"; then
    CONTINUE_UNCLOSED=$(unresolved_closure_pending "${DOC:-}" "$3")
    [ -z "$CONTINUE_UNCLOSED" ] || return 1
    predicate_implement "$1" "$2" "$3"
    return
  fi
  predicate_implement "$1" "$2" "$3" || return 1
  CONTINUE_MISSING=$(residual_share_missing "$DOC" "$3" "$RUN_DIR/halt" "$RUN_DIR/$3.plan.md")
  [ -z "$CONTINUE_MISSING" ]
}

predicate_implement() {
  # The git-state ladder, evaluated in the MAIN tree, in cutpoint order. A run
  # that answered in prose and moved on makes no commit, so the ladder is false
  # and the driver never consults the stage's self-report.
  # The root and the slug are the SEGMENT's, not the run's. Evaluating this in
  # the home repository at N>1 asks git about a branch that was never created
  # there, so every segment outside the home repo fails the ladder and parks as
  # a hollow success — a correct implementation reported as having produced
  # nothing.
  local branch="$1" pre_head="$2" seg="$3" root slug
  root=$(seg_root "$seg") || return 1
  slug=$(seg_slug "$seg")
  ( cd "$root" || exit 1
    git rev-parse --verify "$branch" >/dev/null 2>&1 || exit 1
    [ "$(git rev-parse "$branch")" != "$pre_head" ] || exit 1
    authorized push || exit 0
    git rev-parse --verify "refs/remotes/origin/$branch" >/dev/null 2>&1 || exit 1
    authorized PR || exit 0
    [ -n "$(gh_q "$slug" pr list --head "$branch" --json number --jq '.[0].number')" ] || exit 1
  )
}

# ---------------------------------------------------------------------------
# Termination classification. Exit status and the artifact predicate are
# independent axes; the halt record is the third. Crossing all three separates
# "it died" from "it believed it was finished".
# ---------------------------------------------------------------------------
# The halt record's path, SCOPED BY ATTEMPT — the same pin, the same legacy arm and
# the same reason as `stage_log_path`.
#
# It was NOT attempt-scoped, and `classify_termination` asks this axis before it
# looks at the exit status or the predicate. `segment_cycle` enters every segment
# at cycle 0, so resuming one run id re-dispatches the identical id; the first
# attempt's record was still sitting at the unsuffixed name, and the second attempt
# was therefore classified `의도된 park` however cleanly it finished — then parked
# while quoting the FIRST attempt's recall command. A segment parked on its first
# attempt cannot be brought back by resuming.
#
# With a pin the scoped name is the only answer, which is what keeps a fresh
# dispatch from reading the previous attempt's record; without one the record is
# either from a driver that predates the scoping or one a harness wrote by hand,
# and the unsuffixed name is right for both.
halt_record_path() {
  local stage="$1" p
  if [ -f "$RUN_DIR/$stage.attempt" ]; then
    printf '%s/halt/%s#%s.md' "$RUN_DIR" "$stage" "$(cat "$RUN_DIR/$stage.attempt")"
    return 0
  fi
  p="$RUN_DIR/halt/$stage.md"
  if [ ! -f "$p" ]; then p="$RUN_DIR/halt/$stage#$(stage_attempt "$stage").md"; fi
  printf '%s' "$p"
}

halt_record_present() {
  local stage="$1" f
  f=$(halt_record_path "$stage")
  [ -f "$f" ] || return 1
  # The closing fence is the terminator. A record whose last non-empty line is
  # not the fence is a crash mid-write, not a halt.
  [ "$(grep -v '^[[:space:]]*$' "$f" | tail -1)" = "<!-- /cc-pipeline-halt v1 -->" ]
}

halt_record_stage_answered() {
  # halt_record_stage_answered <record path> — 0 when this run's ledger holds a
  # `중단 답` row carrying both `중단 기록=<that path>` and `답한 주체=스테이지`:
  # the design stage registered the gate-checked answer to its own
  # `ladder-unsettled` record and froze the document in the same session, so
  # the record is no longer a reason to park. Both classifier copies — the
  # driver's `classify_termination` and the gate's settlement chain, which
  # sources this file — ask this one function, so the two read one ledger and
  # one rule.
  #
  # Fields are compared by string equality after splitting on ` | `, never as a
  # regex: a record path is an operand, not a pattern. No ledger, or an empty
  # one, is no such row (the unit tests call the classifier without a ledger).
  local rec="$1"
  [ -n "$rec" ] && [ -n "${LEDGER:-}" ] && [ -s "$LEDGER" ] || return 1
  run_section_rows '중단 답' | awk -v r="중단 기록=$rec" -v a="답한 주체=스테이지" '
    { n = split($0, f, "|"); hr = 0; ha = 0
      for (i = 1; i <= n; i++) {
        v = f[i]; sub(/^ +/, "", v); sub(/ +$/, "", v)
        if (v == r) hr = 1
        if (v == a) ha = 1
      }
      if (hr && ha) { found = 1; exit }
    }
    END { exit (found ? 0 : 1) }'
}

# ---------------------------------------------------------------------------
# THE HALT RECORD'S SHAPE. The option-line rule `halt_option_lines` this file
# and the gate read is defined once in `liveness.sh`, which this file sources
# near its top: the read-only tools that source `liveness.sh` alone need it for
# the answer state.
# ---------------------------------------------------------------------------
halt_record_wellformed() {
  # halt_record_wellformed <file> — one defect word per line on stdout, from a
  # closed set of seven, and 0 when there is none, 1 otherwise:
  #   머리줄 없음      the first line does not start `<!-- cc-pipeline-halt v1;`
  #   닫는 펜스 없음   the last non-empty line is not the closing fence
  #   닫는 펜스 중복   the closing fence appears more than once
  #   스텝 없음        no line starts `**스텝**: `
  #   선택지 줄 밖     a `**선택지**:` line carries text after the colon that is
  #                    not `(없음)`-led — the options were written on that line
  #   해소 확인 문법   the two confirmation fields break their grammar, or only
  #                    one of them is there
  #   반증 정지 선택지 없음
  #                    an `implement-unattended` record whose `**스텝**` begins
  #                    with one of the four refutation tokens
  #                    (`halt_refutation_token`) has no option line
  #                    (`halt_option_lines`): a refutation stop always offers
  #                    its options. Every other record without options — an
  #                    external wait, a screen slice's person-only stop, a base
  #                    move's stop — is not this defect.
  # NOTHING ELSE IS A DEFECT. An option-shaped line outside the option block is
  # a shape the contract allows, and `**선택지**: (없음)` with option-shaped
  # lines under it reads as a record without options. `**스킬**`, `**분류**`
  # and `**질문 문면**` are not asked for. The confirmation fields are judged by
  # their grammar only, not by where they stand or which record carries them.
  #
  # THE GRAMMAR: ``**해소 확인 명령**: `<argv>` `` — one pair of backticks
  # around words split by single ASCII spaces, no leading or trailing space and
  # none of `' " `` ` `` $ ; | & < > ( ) * ?` or a tab — and
  # ``**해소 기대 출력**: `<one line>` `` with no backtick inside.
  local f="$1" out
  if [ ! -f "$f" ]; then
    printf '머리줄 없음\n닫는 펜스 없음\n스텝 없음\n'
    return 1
  fi
  out=$(LC_ALL=C awk -v bad="'\"\`\$;|&<>()*?" '
    function argv_ok(v,   a, i) {
      if (v !~ /^ `[^`]+`$/) return 0
      a = substr(v, 3, length(v) - 3)
      if (a ~ /^ / || a ~ / $/ || index(a, "  ") || index(a, "\t")) return 0
      for (i = 1; i <= length(bad); i++) if (index(a, substr(bad, i, 1))) return 0
      return 1
    }
    NR == 1 && index($0, "<!-- cc-pipeline-halt v1;") != 1 { hd = 1 }
    $0 == "<!-- /cc-pipeline-halt v1 -->" { nf++ }
    $0 !~ /^[ \t]*$/ { last = $0 }
    index($0, "**스텝**: ") == 1 { st = 1 }
    index($0, "**선택지**:") == 1 {
      r = substr($0, length("**선택지**:") + 1); sub(/^[ \t]+/, "", r)
      if (r != "" && index(r, "(없음)") != 1) ob = 1
    }
    index($0, "**해소 확인 명령**:") == 1 { nc++; if (!argv_ok(substr($0, length("**해소 확인 명령**:") + 1))) gb = 1 }
    index($0, "**해소 기대 출력**:") == 1 { ne++; if (substr($0, length("**해소 기대 출력**:") + 1) !~ /^ `[^`]+`$/) gb = 1 }
    END {
      if (NR == 0) hd = 1
      if (hd) print "머리줄 없음"
      if (last != "<!-- /cc-pipeline-halt v1 -->") print "닫는 펜스 없음"
      if (nf > 1) print "닫는 펜스 중복"
      if (!st) print "스텝 없음"
      if (ob) print "선택지 줄 밖"
      if (nc + ne > 0 && (nc != 1 || ne != 1 || gb)) print "해소 확인 문법"
    }' "$f" 2>/dev/null) || true
  if [ "$(sed -n 's/^\*\*스킬\*\*: //p' "$f" 2>/dev/null | sed -n '1p' | sed 's/[[:space:]]*$//')" = "implement-unattended" ] \
     && halt_refutation_token "$f" \
     && [ -z "$(halt_option_lines < "$f")" ]; then
    out="${out:+$out
}반증 정지 선택지 없음"
  fi
  [ -n "$out" ] || return 0
  printf '%s\n' "$out"
  return 1
}

halt_record_malformed_of() {
  # halt_record_malformed_of <record path> — the last file the record was moved
  # to by `halt_record_settle_malformed` (`<path>.malformed`, then `-2`, `-3`
  # …); 1 when there is none.
  local p="$1" m k=2
  [ -f "$p.malformed" ] || return 1
  m="$p.malformed"
  while [ -f "$p.malformed-$k" ]; do m="$p.malformed-$k"; k=$((k + 1)); done
  printf '%s' "$m"
}

halt_record_format_clue() {
  # halt_record_format_clue <stage> — prints the fixed clue `중단 기록 형식 결함`
  # and returns 0 when this attempt's halt record is a non-empty file the format
  # predicate finds a defect in, or when it is gone and this attempt's
  # `.malformed` is there (a settler moved it, so classifying the attempt again
  # gives the same answer). Returns 1 otherwise.
  #
  # ONLY ON AN ATTEMPT-SCOPED PATH. Without `<stage>.attempt` the path is the
  # legacy unsuffixed fallback of `halt_record_path`, a record nobody can tie to
  # this attempt, and it is not judged.
  local stage="$1" p
  [ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/$stage.attempt" ] || return 1
  p=$(halt_record_path "$stage")
  if [ -e "$p" ]; then
    [ -s "$p" ] || return 1
    ! halt_record_wellformed "$p" >/dev/null || return 1
  else
    halt_record_malformed_of "$p" >/dev/null || return 1
  fi
  printf '%s' '중단 기록 형식 결함'
}

halt_record_settle_malformed() {
  # halt_record_settle_malformed <stage> — the move a row writer makes once it
  # has settled an attempt whose halt record is malformed: the record goes to
  # `<name>.md.malformed` in the same directory (`-2`, `-3` … when that name is
  # taken; nothing is overwritten), so no reader of `halt/*.md` counts it as a
  # stop. Prints the path it now has and returns 0; returns 1 when the attempt
  # has no malformed record. IDEMPOTENT: when the record is gone and this
  # attempt's `.malformed` is there, another settler already moved it, and that
  # path is printed without moving anything. The classifier never moves: it is
  # called inside command substitutions and must stay a pure reading.
  local stage="$1" p dst k=2
  halt_record_format_clue "$stage" >/dev/null || return 1
  p=$(halt_record_path "$stage")
  if [ ! -e "$p" ]; then
    halt_record_malformed_of "$p"
    return $?
  fi
  dst="$p.malformed"
  while [ -e "$dst" ]; do dst="$p.malformed-$k"; k=$((k + 1)); done
  mv -n "$p" "$dst" 2>/dev/null || true
  [ -e "$dst" ] && [ ! -e "$p" ] || return 1
  printf '%s' "$dst"
}

halt_record_format_message() {
  # halt_record_format_message <moved record> — the whole message that continues
  # a stage whose halt record was malformed, for the driver's `continue_or_park`
  # and the gate's `gate_continuation_argv` alike. The defects are read again
  # from the moved file, so the message names what the stage actually wrote.
  local m="$1" defects rf=''
  defects=$( { halt_record_wellformed "$m" || true; } | awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }')
  case ", $defects," in
    *', 반증 정지 선택지 없음,'*)
      rf=' 구현 스테이지의 반증 정지는 `재수렴`(대기 블록이 있고 파킹 항목이 아닐 때)과 `파킹` 을 싣는다 — `**선택지**: (없음)` 으로 쓰지 마라.' ;;
  esac
  printf '%s' "이 스테이지가 쓴 중단 기록의 형식이 공유 계약 v1 과 맞지 않아 중단으로 받지 않았다 — 결함: ${defects:-판독 불가}. 그 기록은 $m 로 옮겼다. 같은 질문을 공유 계약(_common/pipeline-sidecar.md §4)의 v1 형식으로 다시 써라: 첫 줄은 머리줄, 마지막 비지 않은 줄에 닫는 펜스 한 번, \`**스텝**\` 줄, 옵션은 콜론 뒤가 빈 \`**선택지**:\` 줄 아래에 한 줄씩.${rf} 기록의 경로는 지금 \`printenv CC_PIPELINE_STAGE_ID\` 로 다시 읽은 값으로 정하고, 앞서 읽은 값을 쓰지 마라. 턴은 셋 중 하나로만 끝난다 — 지시가 지목한 산출물을 쓴다, 정지 기록을 쓴다, 판단 표지를 게이트에 낸다."
}

halt_step_is_external_wait() {
  # halt_step_is_external_wait <halt record> — 0 when the record is a
  # `precondition-failed` halt whose `**스텝**` starts with
  # `Step 1 외부 선행 미충족`: the segment waits on something outside the run
  # (another pull request's merge, another repository's release), which is not
  # a defect of the plugin.
  [ -f "$1" ] || return 1
  [ "$(sed -n 's/^\*\*분류\*\*:[[:space:]]*//p' "$1" 2>/dev/null | sed -n '1s/[[:space:]]*$//p')" = "precondition-failed" ] || return 1
  case "$(sed -n 's/^\*\*스텝\*\*: //p' "$1" 2>/dev/null | sed -n '1p')" in
    'Step 1 외부 선행 미충족'*) return 0 ;;
  esac
  return 1
}

stage_session_id() {
  # The id the HARNESS assigned, read back from the stage's own stream, with the
  # derived value as the fallback. This is what makes the implementation/review
  # separation rule mean anything: while ids are DERIVED from
  # `run|doc|stage|attempt` they differ by construction, so comparing them is a
  # tautology that passes on every run — including the ones the rule exists to
  # catch.
  local stage="$1" out sid=""
  out=$(stage_log_path "$stage")
  if [ -f "$out" ]; then
    # `sed -n … ; q` rather than `| head -1`: under `pipefail` an early-exiting
    # reader on the right of a pipe kills the writer with SIGPIPE and the whole
    # pipeline reports failure. The driver has been bitten by that shape before,
    # and its own self-test refuses it.
    sid=$(sed -n '/"session_id":"/{s/.*"session_id":"\([^"]*\)".*/\1/p;q;}' "$out")
  fi
  [ -n "$sid" ] || sid=$(session_uuid "$stage" "$(stage_attempt_pinned "$stage")")
  printf '%s' "$sid"
}

stage_session_id_strict() {
  # stage_session_id_strict <스테이지 id> — the id the HARNESS assigned, and
  # NOTHING ELSE. Empty when the stage left no stream, when the stream carries
  # no id, or when what it carries is not the shape a session id has.
  #
  # THE FALLBACK ABOVE IS RIGHT FOR ITS CALLER AND WRONG FOR THIS ONE. A
  # `stage-result` row wants the field filled, so a derived id there beats a
  # blank. A RE-ATTACHMENT wants a session the harness actually opened: handed a
  # derived id, `--resume` names a session that never existed, and the failure is
  # silent in the worst direction — the stage comes up with none of the context
  # the re-attachment exists to preserve while the driver's log says it was
  # resumed. An empty value falls through to a fresh dispatch, which is honest.
  #
  # THE SHAPE IS CHECKED, and that check is load-bearing rather than tidiness.
  # This value is read out of a file under the run directory and then handed to
  # the harness as an argument. The extractor's `[^"]*` accepts a space, so a
  # planted log could carry `<uuid> --settings /somewhere/evil.json` — and the
  # harness takes the LAST `--settings`, which is the file carrying the gate
  # hook. A re-attached stage would then run with no gate at all. Two things
  # stop that and both are kept: this shape check, and the caller passing the
  # flag as array elements rather than splicing a string. Either alone would do
  # today; the pair is what keeps a later edit to one of them from re-opening it.
  local stage="$1" out sid=""
  out=$(stage_log_path "$stage")
  if [ -f "$out" ]; then
    sid=$(sed -n '/"session_id":"/{s/.*"session_id":"\([^"]*\)".*/\1/p;q;}' "$out")
  fi
  run_session_id_shape_ok "$sid" || sid=""
  printf '%s' "$sid"
}

run_session_id_shape_ok() {
  # run_session_id_shape_ok <sid> — 0 for the shape a harness session id has:
  # 8-4-4-4-12 and nothing outside `0-9a-fA-F-`. ONE PREDICATE FOR TWO READERS:
  # the re-attachment above, and the gate's resume-binding reader, which must
  # never group the `미상` a settlement writes into one "session" across
  # attempts and runs. Two copies of the check are how one of them drifts.
  case "${1:-}" in
    ????????-????-????-????-????????????) ;;
    *) return 1 ;;
  esac
  case "$1" in
    *[!0-9a-fA-F-]*) return 1 ;;
  esac
  return 0
}

answered_judgment_stage() {
  # answered_judgment_stage <세그먼트> <스테이지 종류> — `<승인 id> <스테이지 id>`
  # for one judgment this segment raised that a person has ANSWERED and no stage
  # has used yet. Empty when there is none, which is the ordinary case.
  #
  # THE ARRAY THE GATE EMITS AND THIS PREDICATE ARE THE SAME QUESTION asked from
  # the two sides that need it: the gate's snapshot is what the ROUTER reads to
  # decide what to do next, and this is what the fixed-graph loop reads to
  # actually re-dispatch. They are computed from the same three ledger facts —
  # the approval's state is `승인`, its issuing row's `절단점` is `판단`, and no
  # `자율 승인` row names `해소 승인=<id>` — rather than one calling the other,
  # because the driver reads the ledger directly everywhere else and a shell-out
  # here would be the only place it did not.
  #
  # SPENT-NESS IS THE EXISTING PREDICATE AND NOT A NEW STATE. An answer that a
  # stage consumed leaves a row naming it; an answer that no stage consumed
  # stays a candidate on the next cycle. That is the intended behaviour and the
  # cycle cap is what bounds it.
  #
  # `막는 세그먼트` HOLDS THE STAGE ID, not the segment id: the gate learns it
  # from `CC_PIPELINE_SEGMENT`, and this driver sets that variable to the stage
  # id when it spawns. The implement stage's absorber in `segment_cycle` keys an
  # emitted judgment on the same dispatch id. So the field already names the
  # re-dispatch candidate.
  #
  # THE STAGE KIND IS PART OF THE MEMBERSHIP TEST, and the `:<segment>:` infix
  # alone was not. A stage id is `<종류>:<세그먼트>:<사이클>`, so the kind sits in
  # the PREFIX and a test that only looked at the infix matched every kind this
  # segment had ever run: an answer to a judgment a review stage raised came
  # back as a candidate in the implement slot, and the implement stage was then
  # re-attached to a session that had been reviewing. A candidate whose kind
  # does not match is left in the list rather than discarded — the router
  # dispatches that kind later and consumes it there.
  #
  # THE LOOKUPS ARE WHOLE FIELDS, as they are in the gate's array. A judgment
  # citing another's id in its `기준` carries that text into its own rows, and
  # a substring match let them speak for the cited id — re-dispatching a refusal
  # as an answer, or never re-dispatching an answer a person gave.
  local seg="$1" kind="$2" id row st iss stg spent
  for id in $( { grep -E '^- `승인`' "$LEDGER" 2>/dev/null || true; } \
               | tr '|' '\n' | sed -n 's/^ *승인 id=//p' | sed 's/[[:space:]]*$//' | sort -u); do
    [ -n "$id" ] || continue
    row=$( { grep -E '^- `승인`' "$LEDGER" 2>/dev/null || true; } \
           | { grep -F "| 승인 id=$id |" || true; } | tail -1)
    st=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *상태=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ "$st" = "승인" ] || continue
    iss=$( { grep -E '^- `승인`' "$LEDGER" 2>/dev/null || true; } \
           | { grep -F "| 승인 id=$id |" || true; } \
           | { grep -F '| 절단점=판단 |' || true; } | tail -1)
    [ -n "$iss" ] || continue
    # `grep -q` on the right of a pipe would exit early, SIGPIPE the writer and
    # — under `pipefail` — report the whole pipeline as failed. The value is
    # captured instead and tested as a string, which is the spelling the rest of
    # this file uses for exactly this reason.
    spent=$( { grep -E '^- `자율 승인`' "$LEDGER" 2>/dev/null || true; } \
             | { grep -F "| 해소 승인=$id |" || true; } | tail -1)
    [ -z "$spent" ] || continue
    stg=$(printf '%s' "$iss" | tr '|' '\n' | sed -n 's/^ *막는 세그먼트=//p' | sed 's/[[:space:]]*$//' | tail -1)
    case "$stg" in "$kind:$seg:"*) ;; *) continue ;; esac
    # A session that left no stream cannot be re-attached, and a derived id
    # would name a session the harness never opened. Falling through to a fresh
    # dispatch is the honest outcome; claiming a resume that cannot happen is not.
    # The stream is found through `stage_log_path`, which honours the attempt
    # pin: this driver pins every dispatch, so its streams are `<stg>#<n>.json`
    # and the unscoped name exists only for a stream an older driver left.
    [ -f "$(stage_log_path "$stg")" ] || continue
    printf '%s %s' "$id" "$stg"
    return 0
  done
  return 0
}

redispatch_spend() {
  # redispatch_spend <승인 id> <스테이지 종류> — how many times this run has
  # re-attached that stage kind on the strength of this one answer, counting the
  # attempt being asked about.
  #
  # ON DISK UNDER `$RUN_DIR`, not in a shell variable. A driver that was cut and
  # resumed starts a fresh process, so an in-memory counter would reset — and the
  # loop this bounds is precisely one that survives a resume, since its inputs
  # are ledger rows the new process reads back.
  local id="$1" kind="$2" f n
  mkdir -p "$RUN_DIR/redispatch"
  f="$RUN_DIR/redispatch/$kind.$id"
  n=$(cat "$f" 2>/dev/null || printf '0')
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  n=$((n + 1))
  printf '%s\n' "$n" > "$f"
  printf '%s' "$n"
}

# ---------------------------------------------------------------------------
# Continuing a stage that ended its turn in prose. Shared with the gate, which
# sources this file: the driver continues from `continue_or_park`, the gate
# from a router's `act --resume` on a `공허한 성공` row, and both read one
# counter, one cap and one message so the two paths cannot drift apart.
# ---------------------------------------------------------------------------
continue_counter_file() {
  # continue_counter_file <key> — the stage id on the driver path, the segment
  # id on the gate path. `/` cannot appear in a file name, so it is folded.
  # Only the writer creates the directory: the gate's termination condition 1
  # reads the count, and a read leaves nothing behind.
  printf '%s/continue/%s' "$RUN_DIR" "$(printf '%s' "$1" | tr '/' '_')"
}

continue_count() {
  # continue_count <key> — continuations already spent. On disk, like
  # `redispatch_spend`, so a restarted driver or supervisor keeps counting.
  local n
  n=$(cat "$(continue_counter_file "$1")" 2>/dev/null || printf '0')
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  printf '%s' "$n"
}

continue_spend() {
  # continue_spend <key> — record one more continuation, echo the new count.
  local n
  n=$(( $(continue_count "$1") + 1 ))
  mkdir -p "$RUN_DIR/continue"
  printf '%s\n' "$n" > "$(continue_counter_file "$1")"
  printf '%s' "$n"
}

continue_message() {
  # continue_message <unmet predicate> — the whole prompt of a continuation.
  # The stage prompt is NOT sent again: resent into a full context it restarts
  # the stage from the top.
  printf '%s' "이 스테이지의 턴이 끝났지만 산출물 술어가 충족되지 않았다: $1. 처음부터 다시 시작하지 말고 멈춘 자리에서 이어 가라. 턴은 셋 중 하나로만 끝난다 — 지시가 지목한 산출물을 쓴다, 정지 기록을 쓴다, 판단 표지를 게이트에 낸다. 진행 요약·다음 할 일 예고·계속할지 묻기는 종단이 아니다."
}

stream_last_num_turns() {
  # stream_last_num_turns <stream> — `num_turns` of the LAST result line, empty
  # when there is none. One process may write several result lines and their
  # counts are not monotone, so the last one is the only defined reading.
  local res
  res=$( { grep '"type":"result"' "$1" 2>/dev/null || true; } | tail -1)
  printf '%s' "$res" | sed -n 's/.*"num_turns":\([0-9][0-9]*\).*/\1/p' | sed -n '1p'
}

transcript_of_session() {
  # transcript_of_session <session id> [<stage id>] — the transcript the harness
  # keeps for that session, found by the id a row recorded rather than one an
  # attempt number derives. Return 1 when there is none. With routing on, the
  # directory is the one the named stage's attempt ran under, as in
  # `transcript_path`; without the stage there is nothing to read.
  local sid="$1" stage="${2:-}" cfg p
  case "$sid" in ''|미상) return 1 ;; esac
  if run_routed; then
    [ -n "$stage" ] || return 1
    cfg=$(stage_config_dir_of "$stage") || return 1
  else
    cfg=$(resolve_account 2>/dev/null) || return 1
  fi
  p=$(find "$cfg/projects" -name "$sid.jsonl" 2>/dev/null | sed -n '1p')
  [ -n "$p" ] || return 1
  printf '%s' "$p"
}

transcript_orgs() {
  # transcript_orgs <transcript> — the `organizationUuid` of every
  # `credential_org` attachment in the transcript, one per line, in order.
  # Nothing when the file is absent or carries no such attachment.
  #
  # THE LINES ARE FILTERED BY A FIXED STRING BEFORE ANY OF THEM IS PARSED. A
  # stage transcript runs to hundreds of megabytes, and the attachment is a few
  # dozen of its lines; `jq` over the whole file would cost the terminal row
  # seconds. Each surviving line is parsed on its own and a broken one is
  # skipped, because a transcript the CLI is still appending to can end mid-line.
  local f="$1"
  [ -f "$f" ] || return 0
  { grep -F '"credential_org"' "$f" 2>/dev/null || true; } \
    | { jq -R -r 'try fromjson catch empty
                  | select(type == "object" and .type == "attachment"
                           and (.attachment.type // "") == "credential_org")
                  | .attachment.organizationUuid // empty' 2>/dev/null || true; }
}

transcript_org_moves() {
  # transcript_org_moves <transcript> — how many times the requesting
  # organization changed between consecutive `credential_org` attachments. 0
  # when the file is absent or carries fewer than two of them. A→B→A is 2: the
  # count is of moves, and every move cost the cache once.
  transcript_orgs "$1" | awk 'NR > 1 && $0 != prev { n++ } { prev = $0 } END { print n + 0 }'
}

transcript_last_org() {
  # transcript_last_org <transcript> — the organization of the last
  # `credential_org` attachment, empty when there is none.
  transcript_orgs "$1" | tail -1
}

transcript_last_ctx() {
  # transcript_last_ctx <transcript> — the context of the last assistant reply,
  # `input_tokens + cache_read_input_tokens + cache_creation_input_tokens`, which
  # is what a re-attachment under another organization writes again cold. Empty
  # when there is no reply with usage. Filtered and parsed per line like
  # `transcript_orgs`, for the same two reasons.
  local f="$1" v
  [ -f "$f" ] || return 0
  v=$( { grep -F '"usage"' "$f" 2>/dev/null || true; } \
       | { jq -R -r 'try fromjson catch empty
                     | select(type == "object" and .type == "assistant"
                              and (.message.usage // null) != null)
                     | .message.usage
                     | ((.input_tokens // 0) + (.cache_read_input_tokens // 0)
                        + (.cache_creation_input_tokens // 0))' 2>/dev/null || true; } \
       | tail -1)
  case "$v" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s' "$v"
}

stage_org_moves_of() {
  # stage_org_moves_of <stage-id> — the `조직 이동` of this attempt's
  # `stage-result` row: the moves its session's transcript recorded, counted
  # over the whole session, so a re-attached attempt reports what the session
  # has been through rather than a per-attempt difference.
  #
  # SILENCE IS THE ORDINARY ANSWER, as for `stage_account_of`. No harness session
  # id, no transcript, or no move prints nothing and the caller puts no field on
  # the row, so a run with no move writes the rows it wrote before. A move is
  # logged once as a warning; nothing is notified.
  local stage="$1" sid f n
  sid=$(stage_session_id_strict "$stage")
  [ -n "$sid" ] || return 0
  f=$(transcript_of_session "$sid" "$stage") || return 0
  n=$(transcript_org_moves "$f")
  case "$n" in ''|0|*[!0-9]*) return 0 ;; esac
  warn "$stage: 세션 $sid 이 실행 중 조직을 ${n}번 옮겼다"
  printf '%s' "$n"
}

reattach_org_note() {
  # reattach_org_note <stage-id> <config dir> <session id> — compare, just before
  # a re-attachment, the organization the session last requested with the one the
  # config directory will request now, and record the pair when they differ.
  #
  # THE LAUNCH GOES AHEAD EITHER WAY; this returns 0 always. A re-attachment is
  # already bound to the account it started on, so a differing organization means
  # the same directory was logged into another one in between, and only a person's
  # login can turn it back. Waiting has no end and a fresh session throws the
  # context away on top of the cold write, so continuing is the cheapest answer —
  # the record is what makes it a choice someone can see.
  #
  # TWO SOURCES, AND EITHER ONE MISSING IS SILENCE: what cannot be compared is
  # not written down as a move. Line 1 of `<stage>.org-reattach` is
  # `<first 8>→<first 8>`, line 2 the last reply's context (empty when unknown).
  local stage="$1" cfg="$2" sid="$3" f old new ctx
  [ -n "$cfg" ] && [ -n "$sid" ] && [ -n "${RUN_DIR:-}" ] || return 0
  f=$( { find "$cfg/projects" -name "$sid.jsonl" 2>/dev/null || true; } | sed -n '1p')
  [ -n "$f" ] || return 0
  old=$(transcript_last_org "$f")
  [ -n "$old" ] || return 0
  [ -f "$cfg/.claude.json" ] || return 0
  new=$(jq -r '.oauthAccount.organizationUuid // empty' "$cfg/.claude.json" 2>/dev/null || true)
  [ -n "$new" ] || return 0
  [ "$old" != "$new" ] || return 0
  ctx=$(transcript_last_ctx "$f")
  write_run_record "$RUN_DIR/$stage.org-reattach" "$(printf '%s→%s\n%s' "${old:0:8}" "${new:0:8}" "$ctx")" \
    || { warn "$stage: 재부착 조직 기록을 쓰지 못했다"; return 0; }
  log "$stage: 세션 $sid 을 다른 조직으로 재부착한다 (${old:0:8}→${new:0:8}, 재기록 추정 ${ctx:-미상})"
  return 0
}

stage_reattach_org_of() {
  # stage_reattach_org_of <stage-id> — line 1 of `<stage>.org-reattach`, the
  # `재부착 조직` of the row; empty when this attempt left no record.
  local f="${RUN_DIR:-}/$1.org-reattach"
  [ -f "$f" ] || return 0
  sed -n '1p' "$f" 2>/dev/null || true
}

stage_reattach_ctx_of() {
  # stage_reattach_ctx_of <stage-id> — line 2 of the same record, the
  # `재기록 추정`; empty when there is no record or no number on it.
  local f="${RUN_DIR:-}/$1.org-reattach" v=""
  [ -f "$f" ] || return 0
  v=$(sed -n '2p' "$f" 2>/dev/null || true)
  case "$v" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s' "$v"
}

stage_open_judgment() {
  # stage_open_judgment <judgment key> — 0 when a `절단점=판단` approval whose
  # issuing row's `막는 세그먼트` is that key, or one of its attempts
  # (`<key>#<n>`), is still `대기`, with its id left in OPEN_JUDGMENT_ID. A
  # stage that emitted a judgment and stopped is waiting on a person, not
  # stuck: continuing it would ask it to answer its own question.
  #
  # THE KEY IS THE ONE THIS DISPATCH'S ABSORBER USED, and nothing wider. It does
  # not match the bare segment or the run-scope `-`, so a judgment another stage
  # raised — the previous cycle's review, or the design stage before an audit —
  # does not stop this one. Matching those turned any open question anywhere in
  # the segment or run into a park of a stage that had asked nothing. On the
  # implement stage the key is a dispatch id, `<종류>:<세그먼트>:<사이클>`, the
  # shape `answered_judgment_stage` selects on — so the question this refuses
  # to continue and the answer that later comes back are keyed alike.
  local key="$1" id row st iss blk
  OPEN_JUDGMENT_ID=""
  for id in $( { grep -E '^- `승인`' "$LEDGER" 2>/dev/null || true; } \
               | tr '|' '\n' | sed -n 's/^ *승인 id=//p' | sed 's/[[:space:]]*$//' | sort -u); do
    [ -n "$id" ] || continue
    row=$( { grep -E '^- `승인`' "$LEDGER" 2>/dev/null || true; } \
           | { grep -F "| 승인 id=$id |" || true; } | tail -1)
    st=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *상태=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ "$st" = "대기" ] || continue
    iss=$( { grep -E '^- `승인`' "$LEDGER" 2>/dev/null || true; } \
           | { grep -F "| 승인 id=$id |" || true; } \
           | { grep -F '| 절단점=판단 |' || true; } | tail -1)
    [ -n "$iss" ] || continue
    blk=$(printf '%s' "$iss" | tr '|' '\n' | sed -n 's/^ *막는 세그먼트=//p' | sed 's/[[:space:]]*$//' | tail -1)
    case "$blk" in "$key"|"$key#"*) OPEN_JUDGMENT_ID=$id; return 0 ;; esac
  done
  return 1
}

stage_parent_id() {
  # The session that spawned it. A FORK inherits its parent, which is what stops
  # a forked session from reviewing its own work by taking a fresh id.
  printf '%s' "${CLAUDE_CODE_SESSION_ID:-${CC_PIPELINE_PARENT_SESSION:-미상}}"
}

classify_termination() {
  # classify_termination <stage> <exit-rc> <predicate-rc>
  local stage="$1" exit_rc="$2" pred_rc="$3" lx why stream
  # A HALT RECORD THE STAGE WROTE MALFORMED is not a stop. Before the halt arm
  # and before the predicate, as the halt axis already stands before both: a
  # record nobody can answer is a turn that ended without its terminal, so it
  # is `공허한 성공` and its continuation asks for the record again. The moved
  # `.malformed` keeps the answer the same on a second reading.
  if [ "$exit_rc" = "0" ] && halt_record_format_clue "$stage" >/dev/null; then
    printf '공허한 성공'; return 0
  fi
  # A record the stage itself answered through the gate's stage arm of
  # `halt-answer` (`답한 주체=스테이지`) is no park reason: the same session
  # went on to freeze the document, so the attempt is judged by the arms below
  # — `정상 완료` when the freeze literal and the frozen document are there, and
  # not otherwise. A record with no such row parks as before.
  if halt_record_present "$stage" \
     && ! halt_record_stage_answered "$(halt_record_path "$stage")"; then
    printf '의도된 park'; return 0
  fi
  # A stage the driver signalled from the limit-shape arm never reaches
  # `stage_collect`, so its `.rc` is the consumer's default and not an
  # observation. The mark the arm left is; it outranks the rc rows below.
  if reap_marked "$stage"; then printf '한도-형상 회수'; return 0; fi
  if [ "$exit_rc" = "0" ] && [ "$pred_rc" = "0" ]; then printf '정상 완료'; return 0; fi
  # A MODEL SAFETY REFUSAL is its own class, read at both exit codes. Below this
  # line an exit 0 lands on `공허한 성공` and anything else on `크래시`, and both
  # misdescribe it: the stage did not end in prose and did not die. Measured: a
  # design stage whose refusal sat in the 13th of 14 result envelopes, the 14th
  # an empty one after a fresh init, was filed `크래시` with its document
  # already saved.
  if stage_refusal_exit "$(stage_log_path "$stage")"; then printf '거절 종료'; return 0; fi
  # A stage that REACHED a decision point and declined to decide for the user is
  # not a stage that attempted nothing, and until this class existed the two
  # were indistinguishable — exit 0, no artifact, no halt record. The measured
  # behaviour is that the correct refusal was punished exactly like a failure:
  # classified hollow, retried once, parked for "no artifact", with the real
  # cause recorded nowhere. Its disposition is a pending approval on that point,
  # never a retry.
  if [ "$exit_rc" = "0" ] && decision_point_reached "$stage"; then
    printf '산출물 없는 정지'; return 0
  fi
  if [ "$exit_rc" = "0" ]; then printf '공허한 성공'; return 0; fi
  # Only a non-zero exit gets here. A stage that died of the usage limit by
  # itself is judged on its own pinned stream, and only once `.rc` exists: that
  # file is written by `stage_collect` after the stage is reaped and removed by
  # `stage_spawn` on every attempt, so its presence is what says this attempt's
  # exit was observed. A stage parked but still running (one the limit-shape arm
  # may not signal) has no `.rc`, reaches here on the caller's fallback `1`, and
  # stays `크래시` as before. The warning goes to stderr: stdout is the class.
  if [ -f "$RUN_DIR/$stage.attempt" ] && [ -f "$RUN_DIR/$stage.rc" ]; then
    stream=$(stage_log_path "$stage")
    lx=0; why=$(stage_limit_exit "$stream") || lx=$?
    if [ "$lx" = "0" ]; then printf '한도 종료'; return 0; fi
    if [ "$lx" = "3" ]; then warn "한도 형상 불완전 ($why) $stream"; fi
  fi
  printf '크래시'
}

decision_point_reached() {
  # The stage's own ndjson is the evidence. Two traces count, and both are
  # things a stage does only when it has arrived somewhere it cannot proceed
  # from: a ToolSearch naming the question tool, or the tool named in a tool_use
  # the harness could not satisfy.
  #
  # The same signal has a second use the design calls out: a ToolSearch naming
  # `AskUserQuestion` with NO halt record is high-precision evidence that the
  # stage improvised instead. That branch lands as `정상 완료` and is otherwise
  # unobservable, so the detector is worth having even where it does not change
  # the classification.
  # Split, not combined: `local a="$1" b="$a"` expands every word BEFORE the
  # builtin assigns any of them, so `$a` is still unset there. It only appeared
  # to work because the sole caller happened to have a local of the same name in
  # scope, and bash's dynamic scoping made it visible.
  local stage="$1"
  local out
  out=$(stage_log_path "$stage")
  [ -f "$out" ] || return 1
  # The question form asks a person exactly as AskUserQuestion does, so a stage
  # that reached for it reached the same kind of point.
  #
  # ONLY THE STAGE'S OWN ACTS ARE READ: a `tool_use` in an assistant frame (or a
  # bare `tool_use` line), and the result envelope's `permission_denials`. A
  # text match over the whole stream also hits every `tool_result` the stage
  # read and every compaction summary, and in this repository the design
  # documents, the skill bodies and this function name the question tool all
  # the time. Measured: every stage stream of one run matched, none of them on
  # a `tool_use`, so each exit-0 attempt that missed its predicate was filed
  # `산출물 없는 정지` instead of `공허한 성공` and parked where it should have
  # been continued. Lines that are not JSON are skipped, not fatal.
  local hit
  hit=$(jq -R -c '
    def q: type == "string" and (. == "AskUserQuestion" or . == "mcp__cc-cmds__question_form");
    def qs: type == "string" and (contains("AskUserQuestion") or contains("mcp__cc-cmds__question_form"));
    (fromjson? // empty) | objects
    | ( ( ( select(.type == "tool_use"),
            (select(.type == "assistant") | .message.content[]? | objects | select(.type == "tool_use")) )
          | select((.name | q) or (.name == "ToolSearch" and (.input.query | qs))) | .name ),
        ( select(.type == "result") | .permission_denials[]? | objects | select(.tool_name | q) | .tool_name ) )' \
    "$out" 2>/dev/null | sed -n '1p')
  [ -n "$hit" ]
}

stage_limit_exit() {
  # stage_limit_exit <stream>
  # Whether one attempt's own stream shows it died of the usage limit, read from
  # typed fields only. The result envelope's prose, `subtype`, `terminal_reason`,
  # the frame's window fields, init contents, session ids and the clock are not
  # read, so re-reading after the reset cannot flip the answer.
  #   exit 0, no output  E ∧ F ∧ R ∧ P ∧ T — a limit death
  #   exit 3, letters    E, but some of F,R,P,T false; the false ones joined by ","
  #   exit 1, no output  not E, and every failure (no argument, no or empty file,
  #                      no jq, a jq error)
  # E  the last `result` object has is_error true and api_error_status 429
  # F  the last `rate_limit_event` has rate_limit_info.status "rejected"
  # R  that frame's rate_limit_info.resetsAt is a number
  # P  no more system/init objects than result objects
  # T  no torn line after the last `result`
  # "Last" is file order over parsed top-level `.type`, never a substring match.
  # A non-blank line that does not parse is torn and is judged, not skipped: a
  # skipping parse would make an older 429 in front of a torn tail the last
  # envelope.
  local stream="${1:-}" verdict
  [ -n "$stream" ] && [ -s "$stream" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  verdict=$(jq -R -n -r '
    reduce (inputs | select(test("\\S"))) as $l
      ({n: 0, torn: -1, e: null, ei: -1, f: null, ni: 0, nr: 0};
       ($l | try {v: fromjson} catch null) as $p
       | if $p == null then .torn = .n
         elif ($p.v | type) != "object" then .
         elif $p.v.type == "result" then .e = $p.v | .ei = .n | .nr += 1
         elif $p.v.type == "rate_limit_event" then .f = $p.v
         elif $p.v.type == "system" and $p.v.subtype == "init" then .ni += 1
         else . end
       | .n += 1)
    | if .e != null and .e.is_error == true
         and ((.e.api_error_status | tostring) == "429") then
        ((.f.rate_limit_info? // null) | if type == "object" then . else {} end) as $info
        | [ (if $info.status == "rejected" then empty else "F" end),
            (if ($info.resetsAt | type) == "number" then empty else "R" end),
            (if .ni <= .nr then empty else "P" end),
            (if .torn < .ei then empty else "T" end) ]
        | if length == 0 then "=" else join(",") end
      else "-" end' "$stream" 2>/dev/null) || return 1
  case "$verdict" in
    '=') return 0 ;;
    [FRPT]*) printf '%s' "$verdict"; return 3 ;;
    *) return 1 ;;
  esac
}

stage_transient_exit() {
  # stage_transient_exit <stream>
  # Whether one attempt's own stream shows it died of a dropped connection or a
  # server error (5xx, 529 among them).
  #   exit 0  the stream is not a limit death, that object's api_error_status is
  #           not 429, and either the terminal object's api_error_status is
  #           500–599 (a number or a numeric string alike) or its text names a
  #           connection error
  #   exit 1  anything else, and every failure (no argument, no or empty file,
  #           no jq, a jq error)
  # THE TERMINAL OBJECT ONLY: the last top-level `result` (its `.result`) or
  # `error` object (its message) in file order. A connection error text inside a
  # `tool_result`, an assistant frame or a compaction summary is not read — a
  # stage that fetched a page saying ENOTFOUND did not die of it, and reading it
  # as transient re-dispatches a deterministic crash. A non-blank line that does
  # not parse is torn and is never taken as the terminal object.
  #
  # A LIMIT DEATH IS NOT TRANSIENT. It has a reset time to wait for, and the
  # limit path is the one that waits for it; a 429 is the same, whatever the
  # rest of its shape.
  #
  # A SERVER ERROR IS READ BY ITS STATUS, NOT ITS TEXT. The terminal object of
  # a stage that died of an API 500 carries `"api_error_status":500`; the text
  # around it ("usually temporary") is wording that can change without notice.
  # The status is compared as a string, as the 429 check is, so a serialization
  # that writes it as "503" is read the same.
  #
  # THE DRIVER AND THE GATE ARE ITS ONLY CALLERS. Each writes the verdict as the
  # row field `일시 원인=예|아니오`, and the router and the seat read that field.
  local stream="${1:-}" verdict
  [ -n "$stream" ] && [ -s "$stream" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  if stage_limit_exit "$stream" >/dev/null; then return 1; fi
  verdict=$(jq -R -n -r '
    def txt: if type == "string" then . elif type == "object" then (.message // "" | tostring) else "" end;
    reduce (inputs | select(test("\\S"))) as $l (null;
      ($l | try fromjson catch null) as $p
      | if ($p | type) == "object" and ($p.type == "result" or $p.type == "error") then $p else . end)
    | if . == null then "-"
      elif (.api_error_status | tostring) == "429" then "-"
      elif ((.api_error_status | tostring) | test("^5[0-9][0-9]$")) then "="
      else
        ([.result, .error, .message] | map(txt) | join(" ")) as $t
        | if any(["ENOTFOUND", "EAI_AGAIN", "ECONNRESET", "ETIMEDOUT", "ECONNREFUSED",
                  ("Can" + ([39] | implode) + "t reach"), "Connection error","fetch failed", "socket hang up"][]; . as $w | $t | contains($w))
          then "=" else "-" end
      end' "$stream" 2>/dev/null) || return 1
  [ "$verdict" = "=" ]
}

net_probe_once() {
  # net_probe_once — one connectivity check against the API host; 0 when it
  # answered. No `--fail`: any HTTP status means the host was reached, which is
  # all a dropped-connection retry needs to know. No header and no credential is
  # sent. The driver's review recovery and the gate's shift launcher call it;
  # the launcher runs inside the gate process, so it is not a graded act.
  #
  # `CC_ORCH_NET_PROBE_CMD` replaces the curl with one executable, run with no
  # arguments, so a test can answer down or up without a network.
  if [ -n "${CC_ORCH_NET_PROBE_CMD:-}" ]; then
    "$CC_ORCH_NET_PROBE_CMD" >/dev/null 2>&1
    return
  fi
  curl --silent --max-time 10 --output /dev/null \
    "${ANTHROPIC_BASE_URL:-https://api.anthropic.com}/" >/dev/null 2>&1
}

net_probe_sleeps() {
  # net_probe_sleeps — the shift launcher's waits before each of its probes, in
  # seconds, one per try. `CC_ORCH_NET_PROBE_SLEEPS` replaces them, so a test
  # can set `0 0 0` and the three tries cost no time.
  printf '%s' "${CC_ORCH_NET_PROBE_SLEEPS:-30 60 120}"
}

stage_refusal_exit() {
  # stage_refusal_exit <stream>
  # 0 when the last `result` envelope whose `num_turns` is above zero carries
  # `stop_reason` "refusal"; 1 otherwise, and on every failure (no argument, no
  # or empty file, no jq, a jq error).
  #
  # NOT THE LAST ENVELOPE. A refused session can be resumed by the harness into
  # a fresh init that ends at once in an empty, zero-turn envelope, and that
  # envelope is the last one in the file — the refusal sits before it. Nor ANY
  # envelope: a session that was refused and then went on to finish its work
  # normally did not end in a refusal. Zero-turn envelopes are skipped because
  # they record no work at all.
  # "Last" is file order over parsed top-level `.type`, as in `stage_limit_exit`;
  # a line that does not parse is skipped here, since a torn tail says nothing
  # about how the last turn that ran ended.
  local stream="${1:-}" verdict
  [ -n "$stream" ] && [ -s "$stream" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  verdict=$(jq -R -n -r '
    reduce (inputs | select(test("\\S")) | (try fromjson catch null)
            | select(type == "object" and .type == "result"
                     and ((.num_turns | if type == "number" then . else 0 end) > 0))) as $r
      (null; $r)
    | if . != null and .stop_reason == "refusal" then "=" else "-" end' "$stream" 2>/dev/null) || return 1
  [ "$verdict" = "=" ]
}

stage_plan_sha256() {
  # stage_plan_sha256 <stream> <segment> — the plan digest an implement stage
  # emitted, for the driver's own S4 rows. The stage writes it as prose,
  # `**plan_sha256**: <64 hex>` in its terminal text, and the plan itself to
  # `<RUN_DIR>/<segment>.plan.md`; the line wins and the file is the fallback,
  # the same order the gate reads them in. Empty when neither is there.
  #
  # WITHOUT THIS FIELD ON A DRIVER ROW, NO DRIVER DISPATCH IS EVER PROCESS B: the
  # implement skill admits process B only against a row carrying the digest,
  # and `implement_process_b` reads the same field. Only the gate wrote it, so
  # on this driver every continuation re-ran process A and the residual check
  # never fired.
  local stream="${1:-}" seg="${2:-}" psha=""
  if [ -n "$stream" ] && [ -s "$stream" ] && command -v jq >/dev/null 2>&1; then
    psha=$( { jq -R -r 'fromjson? | select(type == "object" and .type == "result") | .result // empty' "$stream" 2>/dev/null \
           | sed -n 's/.*plan_sha256[^0-9a-f]*\([0-9a-f]\{64\}\).*/\1/p' | tail -1; } || true)
  fi
  if [ -z "$psha" ] && [ -n "$seg" ] && [ -f "$RUN_DIR/$seg.plan.md" ]; then
    psha=$(shasum -a 256 "$RUN_DIR/$seg.plan.md" | cut -d' ' -f1)
  fi
  printf '%s' "$psha"
}

segment_process_b() {
  # segment_process_b <segment> — 0 when the next implement attempt of that
  # segment is process B, judged from the `stage-result` rows standing now.
  # Read at the moment an attempt is classified and before its own row is
  # written, so the rows it sees are the ones that stood when it was launched:
  # a continuation of the attempt that emitted the plan is process B, which a
  # value read once before the first dispatch of the cycle could not say.
  { run_section_rows 'stage-result' '재계획' || true; } | { grep -F "| 세그먼트=$1 |" || true; } \
    | implement_process_b
}

reconverge_row() {
  # reconverge_row <segment> <stage id> [<종단 부류>] — the `stage-result` row of
  # a driver re-convergence, written for EVERY one the driver dispatched. The
  # class is the one `classify_termination` gave that stage, `정상 완료` when the
  # caller passes none.
  #
  # A RE-CONVERGENCE THAT DID NOT END ON ITS LITERAL LEAVES A ROW TOO. A failed
  # one is told apart in the row rather than by its absence: with no row, a
  # second pass over the same ledger and the morning reader cannot see that it
  # was dispatched.
  #
  # `세그먼트` is the value the gate stamps on every row about this stage, so a
  # re-convergence on a run-scope key reads the same on both writers.
  #
  # A RE-CONVERGENCE VOIDS THE SEGMENT'S PLAN, and this row is how that is said.
  # The implement skill and `implement_process_b` count only `plan_sha256` rows
  # after the segment's last `종류=reconverge` row; the S4 rows carry the digest,
  # so without this row the next S4 dispatch is admitted as process B on a plan
  # derived from the document before the edit.
  #
  # Written for every re-convergence that ended on its terminal literal, the
  # `불필요` one that left the document unchanged included: whether the document
  # moved is measured only after the ladder, and a plan re-derived from an
  # unchanged document costs one process A. That process A commits nothing, and
  # the S4 arm judges it against the HEAD it was dispatched on
  # (`s4_attempt_base`), so it is continued into process B rather than filed
  # `정상 완료` on the previous cycle's commit.
  local seg="$1" sid="$2" class="${3:-정상 완료}" rseg
  rseg=$(run_gate_call gate_stage_row_segment "$seg" reconverge 2>/dev/null) || rseg=""
  [ -n "$rseg" ] || rseg="$seg"
  local dsf dsw
  dsf=$(doc_size_field "$sid"); dsw=$(doc_size_warn_field "$sid")
  ledger_row 'stage-result' "세그먼트=$rseg" "스테이지=S1'" "파견 id=$sid" "종류=reconverge" \
    "종료 코드=$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')" \
    "실행 버전=$(stage_attempt_pinned "$sid")" "세션 id=$(stage_session_id "$sid")" \
    "부모=$(stage_parent_id)" "압축 창=$(stage_window_of "$sid")" "레인=$(stage_lane_of "$sid")" \
    ${dsf:+"$dsf"} ${dsw:+"$dsw"} \
    "기록자=드라이버" "종단 부류=$class" "실패 서명=$(row_signature "$sid" reconverge "$class" - -)"
  absorb_stage_judgment "$sid" "$sid" "$(seg_alias "$seg")"
  void_segment_plan "$seg"
}

void_segment_plan() {
  # void_segment_plan <segment> — move the segment's plan file aside, once a
  # `종류=reconverge` row has voided the plan it holds.
  #
  # THE ROW ALONE DOES NOT VOID THE DIGEST, because the plan file outlives it.
  # Both writers of an implement row fall back to hashing `<segment>.plan.md`
  # when the stream names no digest, and they do not ask when the file was
  # written. A first process A after the re-convergence that crashes or is
  # refused before it writes its new plan would then leave a row carrying the
  # old digest after the re-convergence row, and the attempt after it would be
  # admitted as process B on the void plan. Kept beside it rather than removed,
  # so the morning reader still has the plan the segment once worked from.
  local seg="${1:-}" f
  [ -n "$seg" ] && [ "$seg" != "-" ] || return 0
  for f in "$RUN_DIR/$seg.plan.md" "$RUN_DIR/implement-$seg.plan.md"; do
    [ -f "$f" ] || continue
    mv -f "$f" "$f.void-$(date +%s)" 2>/dev/null || warn "$seg: 무효화된 계획 파일을 옮기지 못했다 — $f"
  done
  return 0
}

# ---------------------------------------------------------------------------
# The review cycle's disposition, read from the gate.
#
# THE DRIVER KEEPS NO COPY OF THE VERDICT. The report's counts, the `cycle` row
# and `다음` — the next disposition after review — all come out of the gate's
# own functions in one child shell, so the driver and a routed run cannot read
# one report two ways or branch on two different tables. The triage judgment
# no longer feeds the row: the report's `발견 요약` does, and the judgment's
# counts are compared with it afterwards.
# ---------------------------------------------------------------------------
CYCLE_BUNDLE_SCRIPT='
  s=$1; a=$2; c=$3; r=$4; l=$5
  cnt=$(gate_review_report_counts "$r") || cnt=""
  sm=$(gate_report_count "$cnt" "요약"); p0=$(gate_report_count "$cnt" "P0")
  p1=$(gate_report_count "$cnt" "P1"); rh=$(gate_report_count "$cnt" "리뷰 HEAD")
  printf "요약=%s\nP0=%s\nP1=%s\n리뷰 HEAD=%s\n" "$sm" "$p0" "$p1" "$rh"
  if [ "$sm" = "정규" ] && [ -n "$rh" ]; then
    rc=0
    lb=$(gate_cycle_row_projected_bytes "$s" "사이클=$c" "P0=$p0" "P1=$p1" \
        "리뷰 HEAD=$rh" "리포트 경로=$r" "lane 결정=$l")
    if [ "${lb:-0}" -gt "$GATE_ROW_MAX" ]; then
      ro=$( ( gate_cycle_row "$a" "$s" "사이클=$c" "P0=$p0" "P1=$p1" "리뷰 HEAD=$rh" \
          "리포트 경로=$r" ) 2>&1 ) || rc=$?
      printf "lane 생략=%s\n" "$lb"
    else
      ro=$( ( gate_cycle_row "$a" "$s" "사이클=$c" "P0=$p0" "P1=$p1" "리뷰 HEAD=$rh" \
          "리포트 경로=$r" "lane 결정=$l" ) 2>&1 ) || rc=$?
    fi
    [ -z "$ro" ] || printf "%s\n" "$ro" >&2
    if [ "$rc" != 0 ]; then
      case "$ro" in *"again without --slice"*) printf "몫 거절=1\n" ;; esac
    fi
    printf "행=%s\n" "$rc"
  else
    printf "행=건너뜀\n"
  fi
  printf "다음=%s\n" "$(gate_segment_review_next "$s")"
  gate_snapshot_review_next_json | sed "s/^/원소=/"
'

cycle_gate_bundle() {
  # cycle_gate_bundle <segment> <alias> <cycle> <report> <lane 결정> — one child
  # shell: the report's `요약` `P0` `P1` `리뷰 HEAD`, the `cycle` row written by
  # `gate_cycle_row` (`행=<rc>`, or `행=건너뜀` when the report gave no
  # canonical count), `다음`, and the snapshot's `review_next` elements as
  # `원소=` lines. Status 9 when the gate cannot be sourced.
  #
  # The row is written in its own subshell because the gate stops the shell on
  # a row over the cap rather than returning, and that stop would take `다음`
  # and the elements with it; the refusal still reaches the caller as `행=`.
  #
  # TWO STEPS OF DEGRADATION AT THE CAP, AND THIS ONE COMES FIRST. `lane 결정`
  # grows by about 50 bytes per triage finding and nothing bounds the count, so
  # the row is projected with it by the gate's own `gate_cycle_row_projected_bytes`,
  # which adds every field the gate writes at its widest value; over
  # `GATE_ROW_MAX`, the key is left off with no marker — a `cycle` row without
  # it is already the routed path's ordinary row — and the bundle prints
  # `lane 생략=<projected bytes>` for the caller to log. Nothing in the tree
  # reads `lane 결정`, while `발견 지문` feeds the stall readings, so the
  # gate's own drop of `발견 지문` is the second step and only runs on a row
  # still over the cap after this one.
  #
  # `몫 거절=1` marks a refusal of the report's other-slice section — the gate's
  # refusal text for those checks names a review without `--slice` as the way
  # out, and that text is what is matched, so the caller can take that way out
  # once instead of parking (`review_redo_reason`).
  run_gate_call eval "set -- $(printf '%q ' "$@"); $CYCLE_BUNDLE_SCRIPT"
}

review_redo_reason() {
  # review_redo_reason <bundle> <recovered 0|1> <slice flag> — why this cycle's
  # review is dispatched once more instead of parking the segment, nothing when
  # the bundle is to be judged as it stands. Two shapes, each the router's:
  #
  #   - a clean recovery whose report has a canonical `발견 요약` and no
  #     `리뷰 HEAD` line. The recovery arm is not bound to write that line and
  #     nothing may stand in for it, so the row has no source; a full review is
  #     what a crashed review got before recovery existed.
  #   - a `cycle` row refused for its other-slice section on a review that
  #     carried `--slice`. The reviewer cannot see which slices have landed, and
  #     this driver merges slices one after another, so the same dispatch would
  #     write the same report again; without `--slice` every finding counts as
  #     this segment's own.
  #
  # The caller asks once per cycle: a second report of either shape parks.
  if [ "$2" = 1 ] && [ "$(bundle_val "$1" '요약')" = "정규" ] && [ -z "$(bundle_val "$1" '리뷰 HEAD')" ]; then
    printf '복구 리포트에 리뷰 HEAD 없음'
    return 0
  fi
  if [ -n "$3" ] && [ "$(bundle_val "$1" '행')" != "0" ] && [ "$(bundle_val "$1" '몫 거절')" = "1" ]; then
    printf '다른 슬라이스 몫 거절'
  fi
  return 0
}

lane_dropped_warn() {
  # lane_dropped_warn <segment> <cycle> <lane 결정> <lane 생략 bytes> — one
  # `warn` line when the cycle bundle left `lane 결정` off its row, naming the
  # segment, cycle, finding count, projected bytes and the value itself; silent
  # when the bundle kept it (empty bytes).
  [ -n "$4" ] || return 0
  local n
  n=$(printf '%s' "$3" | jq 'length' 2>/dev/null) || n='?'
  warn "$1: cycle 행이 상한을 넘어 「lane 결정」 을 빼고 기록했다 — 사이클 $2, 발견 ${n:-?}건, ${4} B — lane 결정=$3"
}

bundle_val() {
  # bundle_val <key=value lines> <key> — the last value of that key.
  printf '%s\n' "$1" | awk -v k="$2" '{ p = index($0, "=") } p && substr($0, 1, p - 1) == k { v = substr($0, p + 1) } END { print v }'
}

bundle_element() {
  # bundle_element <bundle> <segment> — this segment's `review_next` element as
  # one compact JSON object, or nothing.
  printf '%s\n' "$1" | sed -n 's/^원소=//p' | sed 's/,[[:space:]]*$//' \
    | jq -c --arg s "$2" 'select(.["세그먼트"] == $s)' 2>/dev/null | tail -1
}

review_next_of() {
  # review_next_of <segment> — `다음` as the gate derives it now, empty when the
  # gate cannot be asked.
  run_gate_call gate_segment_review_next "$1" 2>/dev/null || true
}

triage_count_mismatch() {
  # triage_count_mismatch <triage json> <report P0> <report P1> — prints nothing
  # when the judgment's four counts equal the report's two; otherwise prints the
  # observation and returns 1 (counts missing) or 2 (counts differ).
  #
  # NOT ASKED AGAIN. The row already carries the report's numbers; a judgment
  # that counted differently is routing findings the loop is not running on, and
  # a second call would only pick between two readings nobody checks.
  local tri="$1" rp0="$2" rp1="$3" t0 t1 f0 f1
  t0=$(printf '%s' "$tri" | jq -r '.p0_count | if type == "number" then tostring else empty end' 2>/dev/null) || t0=""
  t1=$(printf '%s' "$tri" | jq -r '.p1_count | if type == "number" then tostring else empty end' 2>/dev/null) || t1=""
  case "$t0" in ''|*[!0-9]*) printf 'p0_count=%s p1_count=%s' "${t0:-(없음)}" "${t1:-(없음)}"; return 1 ;; esac
  case "$t1" in ''|*[!0-9]*) printf 'p0_count=%s p1_count=%s' "$t0" "${t1:-(없음)}"; return 1 ;; esac
  f0=$(printf '%s' "$tri" | jq -r '[.findings[]? | select(.severity == "P0")] | length' 2>/dev/null) || f0=""
  f1=$(printf '%s' "$tri" | jq -r '[.findings[]? | select(.severity == "P1")] | length' 2>/dev/null) || f1=""
  if [ "$t0" = "$rp0" ] && [ "$t1" = "$rp1" ] && [ "$f0" = "$rp0" ] && [ "$f1" = "$rp1" ]; then
    return 0
  fi
  printf 'p0_count=%s p1_count=%s findings P0=%s P1=%s · 리포트 P0=%s P1=%s' "$t0" "$t1" "${f0:-?}" "${f1:-?}" "$rp0" "$rp1"
  return 2
}

residual_park() {
  # residual_park <segment> <alias> <branch> <worktree> <base sha> <plan digest>
  #               [<extra basis>]
  # — the `리뷰 잔여` disposition: one issue that names what the re-check left,
  # then a cone park that carries it. Always returns 1, the segment is parked.
  #
  # AN ISSUE THAT COULD NOT BE FILED DOES NOT HOLD THE PARK BACK. The verb
  # refusing (no pull request) or `gh` failing still parks with the same
  # reason, without `이슈=`, and the failure goes into `근거`: the segment
  # stopped either way, and the morning reader learns why from the row.
  local seg="$1" al="$2" branch="$3" wt="$4" sbase="$5" pdig="$6" more="${7:-}"
  local slug pr out rc=0 t f cls u="" why="" try
  slug=$(alias_slug "$al")
  pr=$(gh_q "$slug" pr list --head "$branch" --json number --jq '.[0].number' || printf '')
  case "$pr" in
    ''|*[!0-9]*) : ;;
    *) ledger_row 'segment' "id=$seg" "상태=실행중" "브랜치=$branch" "PR=$pr" "레포=$slug" \
         "베이스 sha=$sbase" "워크트리=$wt" "plan-binding-digest=$pdig" ;;
  esac
  out=$(run_gate_call gate_residual_body "$seg") || rc=$?
  t=$(bundle_val "$out" '잔여 제목'); f=$(bundle_val "$out" '잔여 본문 파일')
  cls=$(bundle_val "$out" '잔여 부류')
  if [ "$rc" != "0" ] || [ -z "$t" ] || [ ! -f "$f" ]; then
    why="잔여 본문 생성 거절(rc=$rc)"
  else
    for try in 1 2; do
      u=$(gh_q "$slug" issue create --title "$t" --body-file "$f" | tail -1) || u=""
      case "$u" in https://*) break ;; *) u="" ;; esac
    done
    [ -n "$u" ] || why="잔여 이슈 생성 실패(재시도 포함)${GH_STDERR:+ — $GH_STDERR}"
  fi
  [ -z "$u" ] || carry_project_add "$u"
  ledger_row 'segment' "id=$seg" "상태=park"
  park "$seg" cone 무효화 "리뷰 잔여" "확인 리뷰 뒤 남은 발견${u:+ — $u}" "(없음)" "" \
    "${cls:-부류 미상}${why:+ · $why}${more:+ · $more}" "$u"
  return 1
}

readonly DISPO_FIX=10 DISPO_NEXT=11

review_disposition() {
  # review_disposition <segment> <alias> <branch> <worktree> <base sha>
  #                    <plan digest> <cycle> <리뷰 HEAD> <P1> <다음> <element>
  # — what the loop does with `다음`. 0: merge; DISPO_FIX: the ladder and the
  # next fix cycle; DISPO_NEXT: the next iteration without a remediation step
  # (a lead fix, a re-convergence or a re-implementation); 1: parked.
  #
  # `P0 + P1 == 0` is still the convergence predicate — it is a row of the
  # gate's table — but the loop also ends on a carry-over merge, and past the
  # cycle cap the gate answers a step of the segment's ladder after every
  # re-check that left findings — `리드 수정`, `재수렴` or `재구현` — until a
  # value that ends the loop: a merge, a carry-over, or `잔여 보류` once the
  # re-checks pass RECHECK_ROUND_CAP, which files one issue and parks.
  local seg="$1" al="$2" branch="$3" wt="$4" sbase="$5" pdig="$6" cycle="$7" rhead="$8" p1="$9"
  local nx="${10}"
  case "$nx" in
    머지|'이월 머지')
      log "$seg: 다음=$nx — 사이클 종료"
      return 0 ;;
    이월)
      if carry_over "$seg" "$al" "$branch" "$wt" "$sbase" "$pdig" "$cycle" "$rhead" "$p1"; then
        nx=$(review_next_of "$seg")
        if [ "$nx" = "이월 머지" ]; then
          log "$seg: P1 ${p1}건을 이슈로 넘겼다 — 다음=이월 머지, 사이클 종료"
          return 0
        fi
        CARRY_WHY="리뷰 이월 행 뒤 다음=${nx:-(읽지 못함)}"
      fi
      # A FAILED CARRY-OVER IS A RESIDUAL, NOT A FIX CYCLE. The carry-over
      # only comes after the re-check, where no implementation is dispatched
      # again; the ledger did not change, so `다음` still reads `이월` and the
      # gate writes the residual body from the carry-over items. The issues
      # that were opened stay open and are named in the basis.
      warn "$seg: 이월 실패 — $CARRY_WHY; 잔여 보류로 간다${CARRY_URLS:+ (열린 이슈: $CARRY_URLS)}"
      ledger_row '자율 승인' "kind=carry-fail" "결정=잔여 보류" "기각된 대안=이월 머지" \
        "근거=$CARRY_WHY${CARRY_URLS:+ · 이슈 $CARRY_URLS}"
      residual_park "$seg" "$al" "$branch" "$wt" "$sbase" "$pdig" \
        "$CARRY_WHY${CARRY_URLS:+ · 이월 이슈 $CARRY_URLS}"
      return 1 ;;
    '리드 수정'|재수렴|재구현) return "$DISPO_NEXT" ;;
    '잔여 보류')
      residual_park "$seg" "$al" "$branch" "$wt" "$sbase" "$pdig"
      return 1 ;;
    '판정 불가')
      park "$seg" cone 무효화 "게이트 park" "리뷰 집계 판정 불가"
      return 1 ;;
    수정) return "$DISPO_FIX" ;;
    *)
      park "$seg" cone 무효화 "게이트 park" "리뷰 없음 — cycle 행 기록 뒤 다음 판정 불일치(다음=${nx:-(빈 값)})"
      return 1 ;;
  esac
}

carry_project_add() {
  # carry_project_add <issue url> — best effort: put the issue on the project a
  # `사전 인가` row of the manifest names in the form `gh project item-add …`.
  # No such row, or a failure, is a warning and nothing else.
  local url="$1" form
  form=$(manifest_preauth_rows | sed -n 's/.*| 형태=\(gh project item-add [^|]*\)|.*/\1/p' \
           | sed -n '1s/[[:space:]]*$//p')
  [ -n "$form" ] || return 0
  # shellcheck disable=SC2086  # the preauthorized form is an argv prefix
  set -- ${form#gh }
  gh "$@" --url "$url" >/dev/null 2>&1 || warn "프로젝트 등록 실패(무시) — $form --url $url"
}

carry_over() {
  # carry_over <segment> <alias> <branch> <worktree> <base sha> <plan digest>
  #            <cycle> <리뷰 HEAD> <P1>
  # — the carry-over procedure the routing shifts follow, run by the driver:
  # one issue per carry-over item of the last cycle, then the `리뷰 이월` row.
  # 0 when the row landed; 1 otherwise, with the issues it opened or reused in
  # CARRY_URLS and the reason in CARRY_WHY.
  #
  # THE BODIES ARE THE GATE'S. The gate writes one body file per item from the
  # same parser that judged the cycle eligible, so the driver files the bytes
  # the review wrote and transcribes nothing.
  local seg="$1" al="$2" branch="$3" wt="$4" sbase="$5" pdig="$6" cyc="$7" rh="$8" n="$9"
  local slug pr out k t f u list urls="" rc=0 try
  CARRY_URLS=""; CARRY_WHY=""
  slug=$(alias_slug "$al")
  # The body names the pull request when there is one, and the gate reads it
  # from a segment row; a segment reviewed before its pull request opens has
  # none, and the gate's body names the branch and the reviewed HEAD instead.
  pr=$(gh_q "$slug" pr list --head "$branch" --json number --jq '.[0].number' || printf '')
  case "$pr" in
    ''|*[!0-9]*) : ;;
    *) ledger_row 'segment' "id=$seg" "상태=실행중" "브랜치=$branch" "PR=$pr" "레포=$slug" \
         "베이스 sha=$sbase" "워크트리=$wt" "plan-binding-digest=$pdig" ;;
  esac
  out=$(run_gate_call gate_carry_body "$seg") || rc=$?
  [ "$rc" = "0" ] || { CARRY_WHY="이월 본문 생성 거절(rc=$rc)"; return 1; }
  k=1
  while [ "$k" -le "${n:-0}" ]; do
    t=$(bundle_val "$out" "이월 $k 제목"); f=$(bundle_val "$out" "이월 $k 본문 파일")
    [ -n "$t" ] && [ -f "$f" ] || { CARRY_WHY="이월 항목 $k 의 제목·본문 없음"; CARRY_URLS="${urls#,}"; return 1; }
    # Reuse before creating: a run that opened the issue and died before the
    # row, or a merge refused after it, comes round to the same item again.
    list=$(gh_q "$slug" issue list --state open --search "\"[이월] $RUN_ID $seg \" in:title" \
             --json number,title,url --limit 100 || printf '[]')
    # Any cycle: a reused issue keeps the cycle it was opened in.
    u=$(printf '%s' "$list" | jq -r --arg s "[이월] $RUN_ID $seg " --arg e " — ${t#* — }" \
          '[.[]? | select((.title | startswith($s)) and (.title | endswith($e))) | .url][0] // empty' 2>/dev/null)
    if [ -z "$u" ]; then
      for try in 1 2; do
        u=$(gh_q "$slug" issue create --title "$t" --body-file "$f" | tail -1) || u=""
        case "$u" in https://*) break ;; *) u="" ;; esac
      done
    fi
    [ -n "$u" ] || { CARRY_WHY="이월 이슈 생성 실패(항목 $k, 재시도 포함)"; CARRY_URLS="${urls#,}"; return 1; }
    urls="$urls,$u"
    carry_project_add "$u"
    k=$((k + 1))
  done
  urls=${urls#,}; CARRY_URLS="$urls"
  rc=0
  run_gate_call gate_review_carry_row "$seg" "사이클=$cyc" "리뷰 HEAD=$rh" "건수=$n" "이슈=$urls" >&2 || rc=$?
  [ "$rc" = "0" ] || { CARRY_WHY="리뷰 이월 행 거절(rc=$rc)"; return 1; }
  return 0
}

refusal_message() {
  # refusal_message — the whole prompt of the one re-attachment a refused stage
  # gets. Shared with the gate, which substitutes it on a router's `--resume`.
  printf '%s' "이 스테이지의 직전 턴이 모델 안전 거절(stop_reason=refusal)로 끝났다. 이미 저장한 산출물은 지우거나 다시 쓰지 말고, 처음부터 다시 시작하지 말고 멈춘 자리에서 이어 가라. 이 재부착은 한 번뿐이며 다시 거절로 끝나면 이 범위는 거절 소진으로 park 된다. 턴은 셋 중 하나로만 끝난다 — 지시가 지목한 산출물을 쓴다, 정지 기록을 쓴다, 판단 표지를 게이트에 낸다."
}

terminal_route_class() {
  # terminal_route_class <class>
  # The class a reader disposes of. `한도 종료` is a subset of what used to be
  # written `크래시` and is disposed of exactly like it, so every comparison and
  # `case` subject goes through here; rows, log lines and park reasons keep the
  # true class. Not named `route_…`: that prefix belongs to route.sh.
  # `거절 종료` is NOT folded: a crash buys a fresh dispatch, and on a design
  # stage that fresh dispatch writes over a document the refused stage had
  # already saved. A refusal gets one re-attachment of its own instead.
  case "${1:-}" in
    '한도 종료') printf '크래시' ;;
    *) printf '%s' "${1:-}" ;;
  esac
}

# ---------------------------------------------------------------------------
# Resume decision table (five rows). Row 5 is the only reachable state after a
# reboot — the absence of the record IS the evidence the process is gone — and
# without it the other four are unreachable in the most common overnight
# interruption. But absence must be corroborated: /var/folders is swept without
# a reboot, so the boot time is compared against the run's start.
# ---------------------------------------------------------------------------
resume_verdict() {
  local stage="$1" pid started b
  started=$(cat "$RUN_DIR/started-at" 2>/dev/null || printf '0')

  if [ ! -f "$RUN_DIR/$stage.pid" ]; then
    b=$(boot_epoch)
    if [ -n "$b" ] && [ "$b" -gt "$started" ]; then printf '재부팅-사망'; else printf '기록부재-탐색필요'; fi
    return 0
  fi
  pid=$(cat "$RUN_DIR/$stage.pid")
  if ! kill -0 "$pid" 2>/dev/null; then printf '사망'; return 0; fi

  # Progress mark and silence counter are PER STAGE, held on disk.
  #
  # A single shared global was latent under serial traversal and an outright
  # misclassification bug the moment two stages overlap — stage B's byte count
  # would read as "progress" for stage A. Making the counter per-stage requires
  # the mark to be per-stage too: consecutive silence cannot be counted for one
  # stage against a mark another stage moved.
  local tr mt age markf silf sil
  # The TRANSCRIPT, not the result envelope. What this buys and what it does
  # not: transcript bytes separate "running" from "stalled", but they cannot
  # separate "slow but progressing" from "growing without producing" — the
  # shared team protocol hangs an ask rather than a kill on this same signal for
  # exactly that reason. The orchestrator's backstop against the second case is
  # not the oracle but the wall-clock deadline and the run cycle budget.
  tr=$(transcript_path "$stage" 2>/dev/null || printf '')
  # An absent transcript early in a stage is normal — the file appears a few
  # seconds in. An absent transcript on a stage that has been alive for a while
  # is the oracle failing to locate its own signal, which reads exactly like a
  # stall and is how a wiring bug once made every healthy stage look stuck. Say
  # it once rather than letting it masquerade.
  if [ -z "$tr" ] && [ $(( $(now_epoch) - started )) -gt 60 ] \
     && [ ! -f "$RUN_DIR/$stage.notranscript" ]; then
    : > "$RUN_DIR/$stage.notranscript"
    warn "$stage: 60초가 지나도 트랜스크립트를 찾지 못했다 — 진행성 오라클이 신호를 잃었을 수 있다"
  fi
  markf="$RUN_DIR/$stage.mark"; silf="$RUN_DIR/$stage.silent"
  mt=$( [ -n "$tr" ] && [ -f "$tr" ] && wc -c < "$tr" | tr -d ' ' || printf '0' )
  age=$(( $(now_epoch) - started ))

  if [ "$mt" != "$(cat "$markf" 2>/dev/null || printf 'x')" ]; then
    printf '%s\n' "$mt" > "$markf"; printf '0' > "$silf"
    printf '진행중'; return 0
  fi
  if machine_slept_since "$(( $(now_epoch) - age ))"; then printf '기계가-잠'; return 0; fi

  # N CONSECUTIVE silent polls, not one.
  #
  # A single comparison classified any stage that had not written for ten
  # seconds as the limit-exhaustion shape. A `terraform apply` waiting on cloud
  # provisioning is quiet for minutes, so it landed in that classification not
  # as a race but as the DEFAULT, every time, within ten seconds. Requiring a
  # run of silences is what separates "quiet" from "stalled".
  sil=$(cat "$silf" 2>/dev/null || printf '0')
  sil=$((sil + 1)); printf '%s' "$sil" > "$silf"
  if [ "$sil" -lt "$STALL_SILENT_POLLS" ]; then printf '침묵중'; return 0; fi
  printf '한도-형상'
}

# ---------------------------------------------------------------------------
# Limit ladder: rotate at a stage boundary, then wait, then a CAPPED backoff,
# then park. No model downgrade — design and review quality must not drift
# overnight, and the rotation removes most of the incentive anyway.
# ---------------------------------------------------------------------------
backoff_wait() {
  # backoff_wait <stage-id> — sleep one interval, non-zero when the cap is hit.
  #
  # The accumulator is CALLER-OWNED and per-stage, held in the volatile run
  # directory. The previous shape declared `local elapsed=0` on every call and
  # returned unconditionally from inside its own loop, so the accumulator was
  # discarded before it could ever grow and the cap was unreachable: the driver
  # polled at the starting interval forever. **A wait whose accumulator resets
  # is not a wait, it is a hang.**
  #
  # `sleep_s` has to persist for the same reason `elapsed` does, and this is
  # the part that is easy to miss. Fixing only `elapsed` leaves the interval
  # pinned at its starting value, so reaching a six-hour cap takes 360 polls —
  # turning one intended kill decision into 360 of them.
  local stage="$1" f elapsed sleep_s
  f="$RUN_DIR/$stage.backoff"
  if [ -f "$f" ]; then
    read -r elapsed sleep_s < "$f"
  else
    elapsed=0; sleep_s="$BACKOFF_START_SECONDS"
  fi
  [ "$elapsed" -ge "$BACKOFF_WALLCLOCK_CAP_SECONDS" ] && return 1

  log "$stage: 한도 대기 ${sleep_s}s (누적 ${elapsed}s / 상한 ${BACKOFF_WALLCLOCK_CAP_SECONDS}s)"
  sleep "$sleep_s"
  elapsed=$((elapsed + sleep_s))
  sleep_s=$((sleep_s * BACKOFF_FACTOR))
  [ "$sleep_s" -gt "$BACKOFF_MAX_SLEEP_SECONDS" ] && sleep_s="$BACKOFF_MAX_SLEEP_SECONDS"
  printf '%s %s\n' "$elapsed" "$sleep_s" > "$f"

  [ "$elapsed" -ge "$BACKOFF_WALLCLOCK_CAP_SECONDS" ] && return 1
  return 0
}

backoff_reset() { rm -f "$RUN_DIR/$1.backoff"; }

# True once this stage has sat out at least one rung IN THIS DISPATCH. The
# accumulator file is written only after a sleep completes, is removed by
# `backoff_reset`, and is cleared again by `stage_spawn`, so its presence is
# exactly "one full rung since the last sign of progress, within the dispatch
# now running". The dispatch scope is what the sidecar's "the first limit-shape
# observation always waits one rung" means: without the spawn-time clear the
# sentence would be true of a stage's first dispatch only.
backoff_served() { [ -f "$RUN_DIR/$1.backoff" ]; }

# reap_mark <stage-id> <reason> — written by the limit-shape arm BEFORE it
# signals, so the classifier can tell a reap from a process that died on its
# own. The file carries the reason for the driver log's reader; the class it
# produces is one value, `한도-형상 회수`, for both reap branches.
reap_mark()   { printf '%s\n' "$2" > "$RUN_DIR/$1.reap-cause"; }
reap_marked() { [ -f "$RUN_DIR/$1.reap-cause" ]; }

# The single predicate every signalling path must consult.
#
# It exists as its own name rather than as a repeated `boundary_idempotent`
# call because the two kill paths were written by different concerns and
# neither author had a reason to look at the other. A named guard is what makes
# "did you check?" answerable by grep.
kill_permitted() { boundary_idempotent "${1%%:*}"; }

# Surfaced in the morning report, and durable in the ledger, because the state
# it names is one only a human can settle.
human_reconcile() {
  ledger_row 'blocked' "대상=$1" "스코프=act" "원인=불명" \
    "사유=외부 상태 불확정" "관측=사람 대조 필요" "재개 명령=(없음)"
  report_append "사람 대조 필요" "$1 — 정체 상한을 넘겼고 신호를 보내지 않았다. 외부 상태를 사람이 확인해야 한다"
}

boundary_idempotent() {
  case "$1" in
    S2|S4|S5|S5R|S8) return 0 ;;   # audit / implement / review / review recovery / merge
    # S5R belongs here for a stronger reason than the S5 it recovers. The
    # recovery arm spawns no sub-agents at all and reads only from disk, and it
    # publishes under an absence condition, so killing it at a boundary destroys
    # nothing that was not already reconstructible from the same directory. A
    # review that is mid-team has more in flight than that, and it is already on
    # this list.
    #
    # S9 is NEVER added here, and the reason is not that it happens to be
    # missing today. An apply is irreversible; "safe to kill at a boundary"
    # would license the driver to interrupt it, and a half-applied state is
    # exactly the outcome this whole stage is built to avoid.
    *)               return 1 ;;   # design, re-convergence and apply are NOT
  esac
}

# ---------------------------------------------------------------------------
# Merge gate (S8).
#
# `gh pr checks` reports "still running" with an exit code of its own — 8 —
# distinct from the 1 it reports for a failure. Reading the call as a boolean
# threw that distinction away and mapped both onto the failure park. Measured on
# a pull request with two checks in flight: the unqualified call returned 8 and
# the `--required` call returned 1 with zero rows. This repository's macOS leg
# runs 30-45 minutes, so an unattended run that pushes and goes straight to
# merge reads its checks at their least settled moment nearly every time, and
# what the morning got was a recorded failure for checks that had not failed —
# sending the reader into logs that were green or empty.
#
# The wait below is the other half. Unattended there is no later turn that comes
# back on its own, so a merge path with no wait cannot ever see a settled check;
# the polling budget is what this run has instead of a person re-checking.
# ---------------------------------------------------------------------------

# The exit code `gh pr checks` uses for "not settled yet". It is a VALUE and not
# a truth, which is the whole reason the boolean form could not tell it from 1.
readonly GH_CHECKS_PENDING=8

# Read at call time rather than frozen at load. The test harness sources this
# file once and then exercises the wait, and an hour-long budget baked in at
# source time would leave that path untestable — which is how it stayed unbuilt.
checks_poll_sec() { printf '%s' "${CC_ORCH_CHECKS_POLL_SEC:-60}"; }
checks_wait_max() { printf '%s' "${CC_ORCH_CHECKS_WAIT_SEC:-3600}"; }

pr_checks_rc() {
  # pr_checks_rc <slug> <pr> <required-only 0|1> — the exit code of ONE probe.
  local slug="$1" pr="$2" req="$3" rc=0
  if [ "$req" = "1" ]; then
    gh_q "$slug" pr checks "$pr" --required >/dev/null || rc=$?
  else
    gh_q "$slug" pr checks "$pr" >/dev/null || rc=$?
  fi
  printf '%s' "$rc"
}

pr_checks_settle() {
  # pr_checks_settle <slug> <pr> <required-only 0|1> — poll until the checks
  # stop reporting pending, and print the LAST exit code observed. Printing the
  # code rather than a boolean is the point: the caller has three dispositions
  # and a boolean carries two.
  #
  # THE BUDGET IS SPENT IN ATTEMPTS, not in elapsed seconds. Spending it in
  # seconds makes a poll interval of zero — a legitimate setting, and the only
  # one a test can use — an interval that never advances the clock, so the loop
  # would never reach its cap.
  #
  # The wall-clock deadline outranks this budget. A merge landing after it is a
  # terminal act nobody authorized for that hour, so waiting past it could only
  # produce one — the same reason the driver runs this gate inline rather than
  # spawning it.
  local slug="$1" pr="$2" req="$3" rc poll cap tries=0 max_tries
  poll=$(checks_poll_sec); cap=$(checks_wait_max)
  if [ "$poll" -gt 0 ]; then max_tries=$(( cap / poll )); else max_tries="$cap"; fi
  while :; do
    rc=$(pr_checks_rc "$slug" "$pr" "$req")
    [ "$rc" = "$GH_CHECKS_PENDING" ] || break
    [ "$tries" -lt "$max_tries" ] || break
    if past_deadline; then break; fi
    tries=$((tries + 1))
    if [ "$poll" -gt 0 ]; then sleep "$poll"; fi
  done
  printf '%s' "$rc"
}

merge_gate() {
  local seg="$1" branch="$2" pr slug al
  al=$(seg_alias "$seg") || al=""
  [ -n "$al" ] || { park "$seg" cone 무효화 "게이트 park" "세그먼트의 레포가 매니페스트에 선언되지 않음"; return 1; }
  slug=$(alias_slug "$al")
  if ! authorized 머지; then
    park "$seg" act 막힘 "인가 한도" "권한 절단점이 머지를 인가하지 않음" "gh -R $slug pr merge $branch"
    return 2
  fi
  pr=$(gh_q "$slug" pr list --head "$branch" --json number --jq '.[0].number' || printf '')
  [ -n "$pr" ] || {
    park "$seg" act 막힘 "게이트 park" "PR을 찾지 못함${GH_STDERR:+ — $GH_STDERR}" "gh -R $slug pr list --head $branch"
    return 2
  }

  # A merge grant does NOT come with an --admin exception. A driver blocked by
  # branch protection that issued itself that exception would be widening the
  # authorization silently.
  local required_rows checks_rc req_only
  # `|| true`, NOT `|| printf '0'`. `grep -c` prints the count on stdout even
  # when the count is zero and THEN exits 1, so the fallback used to append a
  # second line and the value became `0\n0` — never the `0` the test below looks
  # for. `set -o pipefail` widens it: any non-zero from `gh` appends the extra
  # line too, so a two-row answer came back as `2\n0`. All four combinations were
  # run in isolation and none of them produced `0`, which pinned `req_only` to 1
  # forever: the settle wait then polled `--required` always, that call answers
  # with zero rows and 1 on a live pull request (measured, above), and the run
  # parked as "필수 체크 실패" without ever having waited. Only the status needs
  # swallowing here; the count is already out.
  required_rows=$(gh_q "$slug" pr checks "$pr" --required | grep -c . || true)
  if [ "$required_rows" = "0" ]; then req_only=0; else req_only=1; fi
  checks_rc=$(pr_checks_settle "$slug" "$pr" "$req_only")
  # PENDING IS ITS OWN DISPOSITION, and it is named as one. A park recorded here
  # says the budget ran out with the checks still running — which is a different
  # thing from a failure, and the difference is what sends the morning reader to
  # the right place.
  if [ "$checks_rc" = "$GH_CHECKS_PENDING" ]; then
    park "$seg" act 막힘 "게이트 park" \
      "체크가 아직 진행 중 — 대기 예산 $(checks_wait_max)초를 넘겼다 (실패가 아니다)" \
      "gh -R $slug pr checks $pr"
    return 2
  fi
  if [ "$checks_rc" != "0" ]; then
    if [ "$req_only" = "0" ]; then
      # Interactively this branch enumerates the failed non-required checks and
      # asks. Unattended the answer never comes, so it IS the park branch.
      park "$seg" act 막힘 "게이트 park" "필수 지정이 없고 비필수 체크가 실패 — 무응답이면 머지 금지" "gh -R $slug pr merge $pr"
    else
      park "$seg" act 막힘 "게이트 park" "필수 체크 실패${GH_STDERR:+ — $GH_STDERR}" "gh -R $slug pr checks $pr --required"
    fi
    return 2
  fi

  # THE LAST READ OF `다음` BEFORE THE MERGE. The loop above branched on it, and
  # the merge rule reads the same facts; reading it again here keeps a merge from
  # being issued on a disposition that is not one of the two merging ones,
  # whichever path reached this line.
  local nx; nx=$(review_next_of "$seg")
  case "$nx" in
    머지|'이월 머지') : ;;
    *) park "$seg" act 막힘 "머지 직전 다음 단언" "다음=${nx:-(읽지 못함)}" "gh -R $slug pr merge $pr"
       return 2 ;;
  esac
  local head_sha
  head_sha=$(gh_q "$slug" pr view "$pr" --json headRefOid --jq '.headRefOid' || printf '')
  # THE MERGED HEAD IS THE REVIEWED HEAD. `--match-head-commit` pins the head
  # this read saw, not the one the review read: a lead fix that committed and
  # crashed before its push leaves the re-check reading the local commit while
  # the server still holds the cap head, and the ledger reads clean over a head
  # nobody re-checked. The router pins its REST merge to the worktree HEAD for
  # the same reason. A head whose tree equals the reviewed one (a rebase that
  # moved nothing, an amend) passes, as it does in the merge rule's ladder.
  local rv_head
  rv_head=$(review_head_of "$seg")
  if ! merge_head_is_reviewed "$seg" "$head_sha" "$rv_head"; then
    park "$seg" act 막힘 "머지 직전 리뷰 HEAD 대조" \
      "PR head ${head_sha:-(읽지 못함)} 가 마지막 cycle 행의 리뷰 HEAD ${rv_head:-(읽지 못함)} 와 다르다" \
      "gh -R $slug pr merge $pr"
    return 2
  fi
  # THE ENFORCEMENT-SURFACE PROVENANCE, THE GATE'S OWN FUNCTION. This merge does
  # not go through the gate's merge act, so the check that act makes is called
  # here, right before the one call that lands the branch.
  local sp_out sp_rc=0
  sp_out=$(run_gate_call gate_surface_provenance "$seg" "$al" 2>/dev/null) || sp_rc=$?
  # 3 is a surface that changed outside a seat apply; any other non-zero status
  # is a check that could not be decided, and the park says which.
  if [ "$sp_rc" != "0" ]; then
    # THE PERSON'S NEXT STEP IS CHOSEN BY THE VERDICT KIND the check printed in
    # its third column, through the gate's own two functions, so this park and
    # the gate's block row and merge warning never disagree about it.
    local sp_resume=''
    if [ "$sp_rc" = "3" ]; then
      sp_resume=$(run_gate_call gate_surface_resume_text \
        "$(run_gate_call gate_surface_verdict_kind "$sp_out" 2>/dev/null)" 2>/dev/null) || sp_resume=''
    fi
    sp_out=$(printf '%s' "${sp_out:-(판정 불가 rc=$sp_rc)}" | tr '\t\n' ' ;')
    if [ "$sp_rc" = "3" ]; then
      park "$seg" act 막힘 "머지 직전 강제 표면 출처" \
        "좌석 적용 밖에서 바뀐 강제 표면 — ${sp_out:0:300}" \
        "${sp_resume:-gh -R $slug pr merge $pr}"
    else
      park "$seg" act 막힘 "머지 직전 강제 표면 출처" \
        "강제 표면 출처 판정 불가 — ${sp_out:0:300}" \
        "gh -R $slug pr merge $pr"
    fi
    return 2
  fi
  gh_q "$slug" pr merge "$pr" --merge --match-head-commit "$head_sha" --delete-branch >/dev/null || {
    park "$seg" act 막힘 "게이트 park" "머지 실패(보호 규칙 가능성) — --admin 은 사용하지 않음${GH_STDERR:+ — $GH_STDERR}" "gh -R $slug pr merge $pr"
    return 2
  }
  # Refresh immediately after the server-side merge so the next segment's
  # `wt_create` branches from a base that actually contains this merge. Without
  # this the sequential-base premise is false from the very first merge.
  base_fetch "$al"
  # The apply worktree pins THIS merge, so the sha is captured here where it is
  # unambiguous rather than re-derived later from a base tip that a concurrent
  # merge may already have moved.
  MERGE_COMMIT=$(gh_q "$slug" pr view "$pr" --json mergeCommit --jq '.mergeCommit.oid' || printf '')
  [ -n "$MERGE_COMMIT" ] || MERGE_COMMIT=$(base_sha "$al")
  # The row is the gate's, so `적용`, the inherited `리뷰 정책` and the landing's
  # `선언 다이제스트` are derived the way a routed run derives them — the gate
  # reads the frozen document through the context `run_gate_call` hands its
  # child. The merge has already landed, so a refusal here cannot undo it: the
  # caller's fields and the landing digest go in by the driver's own writer, and
  # the warning names why the gate refused. That row carries no `적용`, which
  # only the gate writes.
  local mbase mwt mdeps ldd mrc=0
  mbase=$(base_sha "$al"); mwt=$(wt_path "$seg") || mwt="-"
  mdeps=$(plan_deps "$seg")
  run_gate_call gate_segment_merged_row "$al" "$seg" "브랜치=$branch" "PR=$pr" "레포=$slug" \
    "머지 커밋=$MERGE_COMMIT" "베이스 sha=$mbase" "워크트리=$mwt" "선행=${mdeps:-없음}" >&2 || mrc=$?
  if [ "$mrc" != "0" ]; then
    warn "$seg: 게이트가 머지됨 행을 거절했습니다(rc=$mrc) — 같은 필드를 드라이버 기록자로 남깁니다"
    ldd=$(landed_decl_field "$seg")
    ledger_row 'segment' "id=$seg" "상태=머지됨" "브랜치=$branch" "PR=$pr" \
      "레포=$slug" "머지 커밋=$MERGE_COMMIT" "베이스 sha=$mbase" "워크트리=$mwt" \
      "선행=${mdeps:-없음}" ${ldd:+"$ldd"}
  fi
  return 0
}

plan_deps() {
  # plan_deps <segment> — the plan's `선행` of that segment, comma-separated, or
  # nothing when it has none.
  local v
  v=$(awk -F'\t' -v s="$1" '$1 == s { print $4; exit }' "$RUN_DIR/plan.tsv" 2>/dev/null \
    | tr -d '`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  plan_uncell "$v"
}

# A LANDING CARRIES THE DECLARATION IT LANDED UNDER. A later run brings it in
# only when it was built to the declaration the document carries then, and a
# reconvergence inside this run can widen the declaration after the plan row —
# so the plan row alone would refuse a landing that holds.
landed_decl_field() {
  # landed_decl_field <segment> — `선언 다이제스트=<hex>` when the frozen
  # document declares <segment>, nothing otherwise
  [ -n "${DOC:-}" ] || return 0
  [ "$(slicing_branch "$DOC")" = "선언통치" ] || return 0
  grep -qxF "$1" <<<"$(slice_ids "$DOC" 2>/dev/null)" || return 0
  printf '선언 다이제스트=%s' "$(slice_decl_digest "$DOC" "$1")"
}

# A SLICE WHOSE DECLARED CUTPOINT IS PR HAS DELIVERED WHEN ITS PULL REQUEST
# STANDS, and the merge that did not follow is not its work. `segment_cycle`'s
# return 4 leaves such a slice with a branch, a review and a PR but no terminal
# row, and the import a later run of the same document makes reads terminal rows
# only — so without this row every re-kickoff built the slice again.
#
# THE DECLARATION DECIDES, NOT WHY THE MERGE STOPPED. The deadline is checked
# before `merge_gate` and `merge_gate` stops on six different grounds, so the
# source of the return 4 says nothing about whether the slice was meant to end at
# a PR. A slice declared with a merge cutpoint gets no row from any source: its
# open PR is unfinished work, and a terminal row would let the next run skip it.
# A plan with no declaration has no cutpoint per slice and gets none either.
#
# THE PR IS OBSERVED, NOT ASSUMED. The row carries the number and head the remote
# reports for the branch, open or merged; a PR the remote cannot show writes
# nothing, and the slice is done again by the next run.
pr_cutpoint_terminal_row() {
  # pr_cutpoint_terminal_row <segment> <branch>
  local seg="$1" branch="$2" c slug obs num st hd
  [ -n "${DOC:-}" ] || return 0
  [ "$(slicing_branch "$DOC")" = "선언통치" ] || return 0
  c=$(slice_field "$DOC" "$seg" '절단점' | tr -d '`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
  [ "$(cutpoint_token "$c" 2>/dev/null || true)" = "PR" ] || return 0
  slug=$(seg_slug "$seg" 2>/dev/null) || slug=""
  [ -n "$slug" ] || { warn "$seg: PR 절단점 종단 행을 쓰지 않습니다 — 원격 슬러그를 알 수 없습니다"; return 0; }
  obs=$(gh_q "$slug" pr view "$branch" --json number,state,headRefOid \
          --jq '"\(.number) \(.state) \(.headRefOid)"' || printf '')
  read -r num st hd <<<"$obs"
  case "$num" in ''|*[!0-9]*) num="" ;; esac
  case "$hd" in ''|*[!0-9a-f]*) hd="" ;; esac
  case "$st" in OPEN|MERGED) : ;; *) st="" ;; esac
  if [ -z "$num" ] || [ -z "$hd" ] || [ -z "$st" ]; then
    warn "$seg: PR 절단점 종단 행을 쓰지 않습니다 — 브랜치 $branch 의 열린(또는 머지된) PR 을 원격 $slug 에서 관측하지 못했습니다"
    return 0
  fi
  local ldd
  ldd=$(landed_decl_field "$seg")
  ledger_row 'segment' "id=$seg" "상태=완료" "PR=$num" "커밋=$hd" "브랜치=$branch" \
    "레포=$slug" "워크트리=$(wt_path "$seg")" ${ldd:+"$ldd"}
}

# ---------------------------------------------------------------------------
# The four run-level caps. Each of them answers "when does this night end?" for a
# different reason, and each records what it stopped.
# ---------------------------------------------------------------------------

# 1 — WALL-CLOCK DEADLINE. A dispatch gate and NEVER a kill signal: a stage in
# flight runs to completion and is classified normally, because killing it would
# manufacture exactly the ambiguous half-done state the rest of this driver
# exists to avoid. But no merge happens after the deadline either — `merge_gate`
# is executed inline by the driver rather than spawned, so "stages in flight
# finish" does not cover it, and a merge landing an hour after the deadline is a
# terminal act nobody authorized for that hour.
#
# The deadline is read in the three spellings the manifest check accepts — `Z`,
# `+HH:MM` and `-HH:MM` — and always as the true instant, whatever the host `TZ`
# is: the wall-clock part is parsed as UTC and the written offset is then
# subtracted.
#
# THE PARSE GOES THROUGH JQ, not `date`. `date -j -f` is BSD and `date -d` is
# GNU, and the test suite that pins this reader runs on both; `fleet.sh` makes
# the same choice for the same reason.
#
# A VALUE IS AN INSTANT ONLY IF IT RENDERS BACK TO ITSELF. The shape match lets
# through `T24:00:00`, month 13 and `09-31`, which a parser either refuses or
# silently rolls into the next day; rendering the parsed wall-clock part again
# and comparing it with the input refuses both outcomes alike. An offset beyond
# ±14:00 names no zone on Earth and is refused with them. The manifest check
# calls this same function, so a value it admits is one this reader can read.
deadline_instant() {
  # deadline_instant <iso> — epoch seconds, or empty when the value is not a
  # real instant in one of the three spellings.
  jq -rn --arg s "$1" '
    ($s | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2})(?<z>Z|[+-][0-9]{2}:[0-9]{2})$")) as $c
    | (($c.d + "Z") | fromdateiso8601) as $u
    | if ($u | todate) != ($c.d + "Z") then empty
      elif $c.z == "Z" then $u
      else (($c.z[1:3] | tonumber) * 3600 + ($c.z[4:6] | tonumber) * 60) as $off
        | if ($c.z[4:6] | tonumber) > 59 or $off > 50400 then empty
          elif $c.z[0:1] == "-" then $u + $off
          else $u - $off end
      end' 2>/dev/null || true
}

# AN UNREADABLE DEADLINE FAILS CLOSED. A present value that does not read as an
# instant warns and is returned as epoch 0, so `past_deadline` reads it as
# passed: the deadline is the outermost bound of the night, and a run that
# cannot tell where it is must stop dispatching and merging rather than carry on
# with no bound at all. The manifest check refuses such a value before start;
# this branch is what is left when the read still fails during the run — jq gone
# from PATH, say — and it must not turn into a night with no bound.
#
# Callers read it as `$(deadline_epoch)`, so a test can replace this one
# function to stand in a deadline; the reading itself is `deadline_epoch_into`.
deadline_epoch() {
  local u
  deadline_epoch_into u
  printf '%s' "$u"
}

# The last `벽시계 마감` text `deadline_epoch_into` converted and its epoch.
# Parsing memo only: the text is read from the manifest on every call, the
# conversion of one text is the same instant whenever it is made, and a text
# that did not convert is not kept, so it is tried again.
DEADLINE_INSTANT_MEMO_IN=''
DEADLINE_INSTANT_MEMO_OUT=''
DEADLINE_INSTANT_MEMO_HAVE=0

deadline_epoch_into() {
  # deadline_epoch_into <out-var> — `deadline_epoch`, assigned instead of
  # printed, with the same warning on an unreadable value.
  local __dee_dl __dee_u
  if [ -z "$MANIFEST" ]; then printf -v "$1" '%s' ''; return 0; fi
  manifest_field_into __dee_dl '인가' '벽시계 마감'
  if [ -z "$__dee_dl" ] || [ "$__dee_dl" = "없음" ]; then printf -v "$1" '%s' ''; return 0; fi
  if [ "$DEADLINE_INSTANT_MEMO_HAVE" = 1 ] && [ "$DEADLINE_INSTANT_MEMO_IN" = "$__dee_dl" ]; then
    __dee_u="$DEADLINE_INSTANT_MEMO_OUT"
  else
    __dee_u=$(deadline_instant "$__dee_dl")
    if [ -n "$__dee_u" ]; then
      DEADLINE_INSTANT_MEMO_IN="$__dee_dl"; DEADLINE_INSTANT_MEMO_OUT="$__dee_u"; DEADLINE_INSTANT_MEMO_HAVE=1
    fi
  fi
  if [ -z "$__dee_u" ]; then
    warn "벽시계 마감을 시각으로 읽지 못했습니다 ($__dee_dl) — 마감이 지난 것으로 다룹니다"
    printf -v "$1" '%s' '0'; return 0
  fi
  printf -v "$1" '%s' "$__dee_u"
}

past_deadline() {
  local d; d=$(deadline_epoch)
  [ -n "$d" ] || return 1
  [ "$(now_epoch)" -ge "$d" ]
}

# EXPECTED STAGE DURATION BY KIND, in seconds — what a stage that waits for an
# account is assumed to need once it spawns, so it is parked rather than started
# when it cannot finish inside the deadline. The run's own finished stages of the
# same kind decide it when there is at least one (their median); these are the
# values used before that.
#
# Measured 2026-10-06T19:33Z (in run 20261006-7c066611) as the median wall time
# of gate-recorded stages (`기록자=게이트`) that ended `정상 완료`, from the run
# ledgers dated 2026-09-21..2026-10-06 (the last run 20261006-ff315145): each
# `stage-result` row joined by its session id to the last result line of its
# stream log, whose `duration_ms` is the duration. Samples: design 58, audit 63,
# implement 738, review 385, reconverge 18. Generic is the median of all of them
# together (1272 stages over 213 runs), because the gate's own generic class had
# 10 samples over 3 runs, too few to stand alone. Live runs were in the sample,
# so a later count moves a little.
#
# THE MEDIAN, NOT A HIGHER PERCENTILE. A larger value parks more stages that
# would have fitted; the price of the median is that about half of the stages
# admitted just before the deadline run past it.
readonly EXPECTED_DURATION_DESIGN_S=512
readonly EXPECTED_DURATION_AUDIT_S=832
readonly EXPECTED_DURATION_IMPLEMENT_S=435
readonly EXPECTED_DURATION_REVIEW_S=283
readonly EXPECTED_DURATION_RECONVERGE_S=308
readonly EXPECTED_DURATION_GENERIC_S=364

# The jq definition that reads the samples: one sample line in, its
# duration in whole seconds out, or nothing when the line is not a sample. A
# line is `<session id><US><last result line of the stream>`; it counts when
# the result line is a JSON object whose `session_id` is that id and whose
# `duration_ms` is a number that floors to a digit string.
readonly STAGE_SAMPLE_JQ_DEF='def stage_sample_seconds:
  (index("\u001f")) as $i
  | .[:$i] as $sid
  | (.[$i + 1:] | try fromjson catch null) as $o
  | select(($o | type) == "object")
  | ($o.session_id // null) as $s
  | select((($s | type) == "string" and ($s | sub("\n+$"; "")) == $sid)
           or (($s | type) == "number" and ($s | tostring) == $sid))
  | ($o.duration_ms // null)
  | select(type == "number")
  | floor
  | select(tostring | test("^[0-9]+$"))
  | (. / 1000 | floor);'

stage_run_samples_into() {
  # stage_run_samples_into <out-var> <class> — the duration samples of this
  # run's stages in that class (design, audit, implement, review, reconverge,
  # or generic for every other kind), one line per `stage-result` row that
  # ended `정상 완료` and carries a session id and a stream: the row's session
  # id, a unit separator, and the last result line of its stream. A gate row
  # names its kind in `종류`; a driver row names a kind code in `스테이지`, read
  # through `stage_kind_of`. The stream is `log/<id>#<attempt>.json` with the id
  # from `파견 id` when the row has one and from `스테이지` otherwise; a sample
  # counts only when that result line carries the row's session id
  # (`stage_sample_seconds`). One `awk` reads the ledger and every row's
  # stream. Every field is the last `<key>=` of the row with leading blanks and
  # trailing whitespace cut.
  local __srs_out="$1" __srs_want="$2" __srs_all __srs_acc='' __srs_kind __srs_st __srs_sid __srs_res
  if [ -z "${LEDGER:-}" ] || [ ! -f "$LEDGER" ]; then printf -v "$__srs_out" '%s' ''; return 0; fi
  __srs_all=$(LC_ALL=C awk -v dir="${RUN_DIR:-}/log/" '
    function fld(k,   i, p, v, out) {
      out = ""
      for (i = 1; i <= n; i++) {
        p = a[i]; sub(/^ */, "", p)
        if (index(p, k "=") == 1) { v = substr(p, length(k) + 2); sub(/[[:space:]]+$/, "", v); out = v }
      }
      return out
    }
    index($0, "- `stage-result`") == 1 && index($0, "종단 부류=정상 완료") > 0 {
      n = split($0, a, "|")
      kind = fld("종류"); st = fld("스테이지"); key = fld("파견 id"); if (key == "") key = st
      att = fld("실행 버전"); sid = fld("세션 id"); res = ""
      if (key != "" && att != "" && sid != "" && sid != "미상" && sid != "-") {
        f = dir key "#" att ".json"
        while ((getline l < f) > 0) if (index(l, "\"type\":\"result\"") > 0) res = l
        close(f)
      }
      if (res != "") print kind "\037" st "\037" sid "\037" res
    }' "$LEDGER" 2>/dev/null) || __srs_all=''
  if [ -n "$__srs_all" ]; then
    while IFS=$'\037' read -r __srs_kind __srs_st __srs_sid __srs_res; do
      [ -n "$__srs_kind" ] || stage_kind_of_into __srs_kind "$__srs_st"
      case "$__srs_kind" in
        design|audit|implement|review|reconverge) ;;
        *) __srs_kind=generic ;;
      esac
      [ "$__srs_kind" = "$__srs_want" ] || continue
      __srs_acc="$__srs_acc$__srs_sid"$'\037'"$__srs_res"$'\n'
    done <<< "$__srs_all"
  fi
  printf -v "$__srs_out" '%s' "${__srs_acc%$'\n'}"
}

stage_expected_duration() {
  # stage_expected_duration <kind> — E in seconds: the median of this run's own
  # finished stages of the same class, the class constant when there are none.
  # With an even count the median is the lower middle value.
  local e
  stage_expected_duration_into e "${1:-}"
  printf '%s' "$e"
}

stage_expected_duration_into() {
  # stage_expected_duration_into <out-var> <kind> — `stage_expected_duration`,
  # assigned instead of printed. The samples and their median take one `awk`
  # and one `jq` whatever the number of finished stages.
  local __sed_out="$1" __sed_cls __sed_samples __sed_med=''
  case "${2:-}" in
    design|audit|implement|review|reconverge) __sed_cls="$2" ;;
    *) __sed_cls=generic ;;
  esac
  stage_run_samples_into __sed_samples "$__sed_cls"
  if [ -n "$__sed_samples" ]; then
    __sed_med=$(jq -nrR "$STAGE_SAMPLE_JQ_DEF"'
      [inputs | stage_sample_seconds] | sort
      | if length > 0 then .[((length + 1) / 2 | floor) - 1] else empty end' 2>/dev/null <<< "$__sed_samples") || __sed_med=''
  fi
  if [ -n "$__sed_med" ]; then printf -v "$__sed_out" '%s' "$__sed_med"; return 0; fi
  case "$__sed_cls" in
    design)     printf -v "$__sed_out" '%s' "$EXPECTED_DURATION_DESIGN_S" ;;
    audit)      printf -v "$__sed_out" '%s' "$EXPECTED_DURATION_AUDIT_S" ;;
    implement)  printf -v "$__sed_out" '%s' "$EXPECTED_DURATION_IMPLEMENT_S" ;;
    review)     printf -v "$__sed_out" '%s' "$EXPECTED_DURATION_REVIEW_S" ;;
    reconverge) printf -v "$__sed_out" '%s' "$EXPECTED_DURATION_RECONVERGE_S" ;;
    *)          printf -v "$__sed_out" '%s' "$EXPECTED_DURATION_GENERIC_S" ;;
  esac
}

wait_ready_at_into() {
  # wait_ready_at_into <out-var> <until> <now> — the release time a waiter
  # plans on, assigned to <out-var>: the router's `until` when it is a number
  # later than now, now otherwise.
  local __wra_u="${2:-}" __wra_now="$3"
  case "$__wra_u" in ''|*[!0-9]*) printf -v "$1" '%s' "$__wra_now"; return 0 ;; esac
  if [ "$__wra_u" -gt "$__wra_now" ]; then printf -v "$1" '%s' "$__wra_u"; else printf -v "$1" '%s' "$__wra_now"; fi
}

wait_past_deadline() {
  # wait_past_deadline <ready-at> <expected> — succeeds when a stage released
  # at <ready-at> cannot finish inside the deadline. A run with no deadline never
  # parks on this; an unreadable one reads as epoch 0 and always does.
  local ready="$1" e="$2" d
  d=$(deadline_epoch)
  [ -n "$d" ] || return 1
  [ $(( ready + e )) -gt "$d" ]
}

wait_request_deadline() {
  # wait_request_deadline <kind> — the `deadline` object a routed request
  # carries, `{deadline_epoch, expected_duration_s}`, or `null` when the run has
  # no deadline. With it the router parks a wait whose release cannot finish in
  # time on the first question, not only on the waiter's own turn.
  local r
  wait_request_deadline_into r "${1:-}"
  printf '%s' "$r"
}

wait_request_deadline_into() {
  # wait_request_deadline_into <out-var> <kind> — `wait_request_deadline`,
  # assigned instead of printed.
  local __wrd_d __wrd_e
  __wrd_d=$(deadline_epoch)
  if [ -z "$__wrd_d" ]; then printf -v "$1" '%s' 'null'; return 0; fi
  stage_expected_duration_into __wrd_e "${2:-}"
  printf -v "$1" '{"deadline_epoch":%s,"expected_duration_s":%s}' "$__wrd_d" "$__wrd_e"
}

kind_pin_resolve() {
  # kind_pin_resolve <kind> — `<lane id> <source>` of the pin a routed request
  # of this kind carries, `<source>` being `run-record` or `host`. Only the
  # visual publish stage pins one, because publishing has to run in the one
  # config directory logged in to the pinned Claude Design account. Prints
  # nothing and returns 0 for every other kind; returns 1 for the visual
  # publish stage when no source names a lane.
  #
  # THE ORDER IS THE MIGRATION'S: the run-local record the gate wrote when the
  # router moved the pin (`$RUN_DIR/visual-lane`), then the document-level
  # record a finished migration of an earlier run left beside the sidecar, then
  # the host file. A run-local record that exists but does not parse is a
  # failure, never a fall back to the next source.
  #
  # WHILE A MOVE WAITS, THE MOVE'S PIN COMES FIRST. A person's `move` outside
  # the run pins the document-level record to a lane logged in as the move's
  # account, but the run-local record may already exist — the first grant's
  # `**승계**` line or a router migration inside the run wrote it — and the pin
  # is not migrated while the move waits, so reading it first would keep the
  # earlier account's lane and park every launch on the move commit's login
  # check. So when the account record waits for a move, the run-local record's
  # `**계정**` differs from the move's account and the document-level record's
  # `**계정**` equals it (case-folded), the document-level `**레인**` is the
  # pin. A move read that fails (rc 2), or a run-local record whose
  # `**계정**` does not read, is a failure like an unreadable record.
  #
  # `CC_PIPELINE_RUN_DIR` IS ALWAYS ASSIGNED ON THE CALL, inherited or not: this
  # runs in the driver and the gate, whose environment may lack this run's value
  # or hold one a routing shift handed down, and `visual-config.sh` finds the
  # record by that variable alone.
  [ "${1:-}" = "visual-publish" ] || return 0
  local lane dl w wrc target racct dlane dacct
  if [ -n "${RUN_DIR:-}" ] && [ -e "$RUN_DIR/visual-lane" ]; then
    lane=$(CC_PIPELINE_RUN_DIR="$RUN_DIR" bash "$ORCH_DIR/visual-config.sh" lane 2>/dev/null) || return 1
    wrc=0
    w=$(visual_move_wait) || wrc=$?
    case "$wrc" in
      0)
        target=$(printf '%s' "${w%% *}" | tr '[:upper:]' '[:lower:]')
        racct=$(sed -n 's/^\*\*계정\*\*: //p' "$RUN_DIR/visual-lane" 2>/dev/null | tail -n 1 \
                  | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
        [ -n "$racct" ] || return 1
        if [ "$racct" != "$target" ] \
           && dl=$(visual_lane_doc_path "${DOC:-}" 2>/dev/null) \
           && dlane=$(visual_lane_doc_field "$dl" 레인) \
           && dacct=$(visual_lane_doc_field "$dl" 계정) \
           && [ "$(printf '%s' "$dacct" | tr '[:upper:]' '[:lower:]')" = "$target" ]; then
          printf '%s run-record\n' "$dlane"
          return 0
        fi
        ;;
      1) ;;
      *) return 1 ;;
    esac
    printf '%s run-record\n' "$lane"
    return 0
  fi
  if dl=$(visual_lane_doc_path "${DOC:-}" 2>/dev/null) \
     && lane=$(visual_lane_doc_field "$dl" 레인) && visual_lane_doc_field "$dl" 계정 >/dev/null; then
    printf '%s run-record\n' "$lane"
    return 0
  fi
  lane=$(CC_PIPELINE_RUN_DIR="${RUN_DIR:-}" bash "$ORCH_DIR/visual-config.sh" lane 2>/dev/null) || return 1
  printf '%s host\n' "$lane"
}

kind_pin_lane_of() {
  # kind_pin_lane_of <kind> — the lane id a routed request of this kind pins,
  # the request's `pin_lane` (`kind_pin_resolve`). Prints nothing and returns 0
  # for every kind but the visual publish stage; returns 1 for that stage when
  # no source names a lane, which the gate turns into a park before the router
  # is asked.
  local r
  r=$(kind_pin_resolve "${1:-}") || return 1
  [ -n "$r" ] || return 0
  printf '%s\n' "${r% *}"
}

kind_pin_source_of() {
  # kind_pin_source_of <kind> — the request's `pin_source` for the pin
  # `kind_pin_lane_of` returns: `run-record` when it came from the run-local or
  # the document-level migration record, `host` when it came from the host
  # file. Prints nothing for another kind or no pin.
  local r
  r=$(kind_pin_resolve "${1:-}" 2>/dev/null) || return 0
  [ -n "$r" ] || return 0
  printf '%s\n' "${r##* }"
}

kind_pin_note() {
  # kind_pin_note <lane> — the run's visual pin record (`route.sh visual-pin-put`)
  # naming <lane>, written beside the lease table where cc-lane's donor ranking
  # reads it and pushes that account's group behind every other candidate.
  #
  # IT IS WRITTEN WHEN THE ROUTER IS ASKED, before the request reaches it, so a
  # PARK leaves the record too: a run whose first question parks because cc
  # holds the pinned account as its donor has the record from that question,
  # cc-lane moves to another donor on its next tick, and the next question gets
  # in. The one PARK before the record exists is accepted rather than resolving
  # the lane in a second place at run start.
  #
  # The lane is taken as given and never resolved again, so the request's
  # `pin_lane` and the record's `account` are the same value. Nothing goes to
  # standard output, which is the request JSON of the caller. Writes nothing
  # when the lane, `RUN_ID` or `RUN_DIR` is empty. Always rc 0: the record only
  # reorders donors, so a failed write warns on standard error and the request
  # goes on unchanged.
  local lane="${1:-}" rc=0
  [ -n "$lane" ] && [ -n "${RUN_ID:-}" ] && [ -n "${RUN_DIR:-}" ] || return 0
  route_visual_pin_put --table "$(run_pace_root)/leases" --run-id "$RUN_ID" --account "$lane" \
    --run-dir "$RUN_DIR" --pinned-at "$(date -u +%s)" >&2 || rc=$?
  [ "$rc" = "0" ] || warn "the visual pin record was not written (rc=$rc, lane $lane) — the request goes on all the same"
  return 0
}

kind_pin_request_json() {
  # kind_pin_request_json <kind> — the request fields of a pin, as one JSON
  # object merged into every router request this driver and the gate build:
  # `pin_lane` and `pin_source` when there is a pin, and `migratable: true` for
  # the visual publish stage, whose blocked pin the router may migrate. `{}`
  # for every other kind. Always valid JSON, so a builder's `--argjson` cannot
  # fail on it. A visual publish request with a pin also leaves the run's
  # visual pin record for that lane (`kind_pin_note`) before the JSON is
  # printed.
  #
  # WHILE A MOVE WAITS THE PIN IS NOT MIGRATABLE. A person's move outside the
  # run pinned this document to a lane logged in as the move's account (on a
  # host with a cc-lane inventory; with none it pins no lane, and the pin is
  # whatever `kind_pin_resolve` reads), and the
  # router picks a migration lane by usage, never by account, so a migration
  # would publish the canvases as another account. Without `migratable` the
  # router keeps the pinned lane and waits or parks on it instead; the move's
  # lane check at launch and the migration grant check below it stay the
  # backstop.
  local lane src mig=true
  [ "${1:-}" = "visual-publish" ] || { printf '{}'; return 0; }
  lane=$(kind_pin_lane_of "$1" 2>/dev/null || true)
  src=$(kind_pin_source_of "$1" 2>/dev/null || true)
  [ -z "$lane" ] || kind_pin_note "$lane"
  if visual_move_wait >/dev/null; then mig=false; fi
  jq -cn --arg pin "$lane" --arg src "$src" --argjson mig "$mig" \
    '(if $mig then {migratable: true} else {} end)
     + (if $pin == "" then {} else {pin_lane: $pin} end)
     + (if $pin == "" or $src == "" then {} else {pin_source: $src} end)' 2>/dev/null \
    || if [ "$mig" = true ]; then printf '{"migratable":true}'; else printf '{}'; fi
}

# ---------------------------------------------------------------------------
# WAITING FOR AN ACCOUNT BEFORE A SPAWN.
#
# When the router answers WAIT, the stage is not parked: the process that would
# spawn it waits in chunks, writes one `stage-wait` row per chunk as a heartbeat
# the liveness watcher can see, and asks the router again after each chunk. The
# gate's detached supervisor and the driver both wait here, so one exhaustion
# meets one rule whichever path dispatched the stage. What differs by path —
# how a heartbeat row is written, how a deadline park is written, how any other
# stop is recorded — is passed in as function names.
#
# The marker `<key>.waiting` is what makes the wait visible: it names the
# waiting process, and readers in `liveness.sh` treat a key whose holder lives
# as not to be dispatched again.
# ---------------------------------------------------------------------------
readonly WAIT_LOOP_DEADLINE_RECOVERY="마감 안에 끝낼 수 없다 — 이 런에서는 기동하지 않는다"

wait_epoch_iso() {
  # wait_epoch_iso <epoch> — the instant in `now_iso`'s byte shape, `-` for none.
  case "${1:-}" in ''|*[!0-9]*) printf '%s' '-'; return 0 ;; esac
  jq -rn --argjson e "$1" '$e | floor | todate' 2>/dev/null || printf '%s' '-'
}

wait_marker_write() {
  # wait_marker_write <file> <key=value>... — the whole marker, atomically.
  local f="$1" tmp
  shift
  tmp=$(mktemp "${f%/*}/.waiting.XXXXXX") || return 1
  if ! printf '%s\n' "$@" > "$tmp" || ! mv -f "$tmp" "$f"; then rm -f "$tmp"; return 1; fi
}

wait_marker_set() {
  # wait_marker_set <file> <key> <value> [<key> <value>]... — the marker with
  # those keys replaced (or added), atomically. rc 1 when there is no marker: a
  # marker that is gone has been taken by settlement or removed by its writer,
  # and is not brought back.
  #
  # When no new value holds a line break, the keys are applied here to the
  # marker's lines read with builtins — each key, in order, rewrites its first
  # line, drops its later ones, or is added at the end, as the `awk` below does
  # per key — and the result is written to the temporary file once.
  local f="$1" tmp nl=$'\n' __wms_l __wms_k __wms_d
  local -a __wms_lines __wms_next
  shift
  [ -f "$f" ] || return 1
  tmp=$(mktemp "${f%/*}/.waiting.XXXXXX") || return 1
  case "$#:$*" in
    0:*|1:*|*"$nl"*|*$'\r'*) ;;
    *)
      __wms_lines=()
      { while IFS= read -r __wms_l || [ -n "$__wms_l" ]; do
          __wms_lines+=("$__wms_l")
        done < "$f"; } 2>/dev/null || { rm -f "$tmp"; return 1; }
      while [ "$#" -ge 2 ]; do
        __wms_k="$1="; __wms_d=0; __wms_next=()
        for __wms_l in ${__wms_lines[@]+"${__wms_lines[@]}"}; do
          case "$__wms_l" in
            "$__wms_k"*) [ "$__wms_d" = 1 ] || __wms_next+=("$__wms_k$2"); __wms_d=1 ;;
            *) __wms_next+=("$__wms_l") ;;
          esac
        done
        [ "$__wms_d" = 1 ] || __wms_next+=("$__wms_k$2")
        __wms_lines=(${__wms_next[@]+"${__wms_next[@]}"})
        shift 2
      done
      # Written to `<tmp>.n` and moved over the temporary file, as the `awk`
      # arm does, so the marker keeps the mode that arm gives it.
      if ! { printf '%s\n' "${__wms_lines[@]}" > "$tmp.n"; } 2>/dev/null \
         || ! mv -f "$tmp.n" "$tmp"; then
        rm -f "$tmp" "$tmp.n"; return 1
      fi
      [ -f "$f" ] || { rm -f "$tmp"; return 1; }
      mv -f "$tmp" "$f"
      return
      ;;
  esac
  if ! cp "$f" "$tmp"; then rm -f "$tmp"; return 1; fi
  while [ "$#" -ge 2 ]; do
    if ! WK="$1" WV="$2" awk 'BEGIN { p = ENVIRON["WK"] "=" }
           index($0, p) == 1 { if (!d) print p ENVIRON["WV"]; d = 1; next }
           { print }
           END { if (!d) print p ENVIRON["WV"] }' "$tmp" > "$tmp.n" \
       || ! mv -f "$tmp.n" "$tmp"; then
      rm -f "$tmp" "$tmp.n"; return 1
    fi
    shift 2
  done
  [ -f "$f" ] || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$f"
}

wait_drop() {
  # wait_drop <marker> — remove this wait's FIFO entry and its marker. The
  # entry is deleted only while it is still this wait's (`kind: wait` with the
  # marker's nonce), so a grant already recorded over the same key is kept.
  local m="$1" lin nonce
  [ -f "$m" ] || return 0
  lin=$(cc_waiting_field "$m" '계보')
  nonce=$(cc_waiting_field "$m" '논스')
  if [ -n "$lin" ] && [ -n "$nonce" ] && [ "$nonce" != "-" ]; then
    route_lease_wait_drop "$(run_pace_root)/leases" "$RUN_ID" "$lin" "$nonce" >/dev/null 2>&1 || true
  fi
  rm -f "$m"
}

wait_fifo_follow() {
  # wait_fifo_follow <marker> <lineage> <holder> <group> <reason> [<kind> [<urgent>]] — keep
  # this wait's FIFO entry in step with the WAIT it was just given. <kind> is the
  # waiting stage's kind; an entry put back carries it as `--kind`, and an empty
  # or absent <kind> puts the entry back with no kind.
  #
  # THE HOST HOLD TAKES THE ENTRY DOWN. It answers a waiter whose account found
  # room with a group-less `host-saturated` WAIT, and the host wait uses no
  # FIFO: an entry left behind would keep every new request of the same group
  # yielding with `fifo-yield` — the stages the host hold lets through included
  # — for as long as the hold lasts. Any other group-less WAIT (a busy lease
  # lock, an empty candidate pool) keeps the entry, so a waiter at the head of
  # its queue is not sent to the back by a passing failure.
  #
  # A WAIT WITH A GROUP AND NO ENTRY OF ITS OWN PUTS ONE BACK, at the end of the
  # queue: a waiter that came back from the host hold to an account wait, or
  # whose first put failed, would otherwise yield to every entry of that group
  # for good. The lease table, not the marker, says whether the entry is there,
  # so a marker that kept a nonce after its entry came down does not stop it.
  #
  # AN URGENT WAIT RE-PUTS A LIVE ENTRY THAT IS NOT MARKED URGENT. <urgent> is
  # `1` when the WAIT envelope carries `urgent: true` (a run marked urgent while
  # this stage was already waiting); the entry is then written again under the
  # same key with `--urgent 1`, which keeps its `seq`, and the marker takes the
  # new entry's nonce — so the waiter moves ahead of the non-urgent waiters
  # without losing its place among the urgent ones. An entry put back carries
  # the same mark. The group-less arm and the host-hold drop do not change.
  local m="$1" lin="$2" holder="$3" grp="$4" why="$5" kind="${6:-}" urg="${7:-}" nonce rec t
  [ "$urg" = "1" ] || urg=""
  [ -f "$m" ] || return 0
  cc_waiting_field_into nonce "$m" '논스'; nonce="${nonce//[[:space:]]/}"
  if [ "$grp" = "-" ]; then
    [ "$why" = "host-saturated" ] || return 0
  fi
  t="$(run_pace_root)/leases"
  if [ "$grp" = "-" ]; then
    [ "$why" = "host-saturated" ] || return 0
    [ -n "$nonce" ] && [ "$nonce" != "-" ] || return 0
    route_lease_wait_drop "$t" "$RUN_ID" "$lin" "$nonce" >/dev/null 2>&1 || return 0
    wait_marker_set "$m" '논스' '-' || true
    return 0
  fi
  if [ -n "$nonce" ] && [ "$nonce" != "-" ] \
     && route_lease_of "$t" "$RUN_ID" "$lin" 2>/dev/null \
          | jq -e --arg n "$nonce" --arg u "$urg" \
              '.kind == "wait" and .nonce == $n and ($u == "" or .urgent == true)' >/dev/null 2>&1; then
    return 0
  fi
  rec=$(route_lease_wait_put --table "$t" --now "$(now_epoch)" --run-id "$RUN_ID" \
          --lineage "$lin" --group "$grp" --inventory "$RUN_DIR/inventory.json" \
          --holder "${holder:-0}" ${kind:+--kind "$kind"} ${urg:+--urgent 1} 2>/dev/null) || return 0
  nonce=$(printf '%s' "$rec" | jq -r '.nonce // "-"' 2>/dev/null || printf '%s' '-')
  [ "$nonce" != "-" ] || return 0
  # An entry the marker does not name is one no drop could find again.
  wait_marker_set "$m" '논스' "$nonce" \
    || route_lease_wait_drop "$t" "$RUN_ID" "$lin" "$nonce" >/dev/null 2>&1 || true
  return 0
}

wait_router_why() {
  # wait_router_why <envelope> — the one-line reading a park row carries.
  printf '%s' "$1" | jq -r '"라우터 판정 \(.verdict // "-") \(.reason // "-")"
        + (if (.recovery // "") != "" then " — \(.recovery)" else "" end)' 2>/dev/null \
    || printf '라우터 판정 미상'
}

wait_seen_kv() {
  # wait_seen_kv <envelope> — the marker line `예비=<one-line JSON array>` that
  # carries the reset passes this wait has seen, `[]` when the envelope has
  # none. The router judges a pass that left the held list as pressed only
  # against this memory, so the two places that create a wait plant it from the
  # first envelope and the loop refreshes it from every WAIT.
  local v
  v=$(printf '%s' "$1" | jq -c 'if (.reserve_seen | type) == "array" then .reserve_seen else [] end' 2>/dev/null) || v=""
  printf '예비=%s' "${v:-[]}"
}

stage_wait_loop() {
  # stage_wait_loop <key> <kind> <marker> <event> <bound> <heartbeat-fn>
  #                 <deadline-fn> <stop-fn> [<ended-fn>]
  #
  # Waits until the router grants, and returns:
  #   0 — GRANT; the envelope is in WAIT_LOOP_ENV, the marker is still there
  #       (the caller removes it once the stage is visibly live);
  #   2 — parked on the deadline: <deadline-fn> wrote the one park row, and the
  #       marker and FIFO entry are gone. A caller that parks on router verdicts
  #       must write nothing more;
  #   3 — stopped for any other reason: <stop-fn> was handed the reason, and the
  #       marker and FIFO entry are gone.
  #
  # The callbacks: <heartbeat-fn> <envelope> writes one `stage-wait` row and
  # fails when it is refused; <deadline-fn> <ready-at> <basis> <recovery>
  # <expected-duration> writes the deadline park, the last argument the stage
  # kind's expected run time in seconds; <stop-fn> <why> records any other stop; <ended-fn>
  # succeeds while the run may still launch a stage and fails once a boundary
  # has ended it. The lineage, the holder and the release time are read from
  # the marker, which the caller has written before the first turn.
  #
  # THE DEADLINE IS JUDGED HERE ON EVERY TURN, not left to the router: the
  # router's own rule never parks a WAIT whose release time is unknown, and a
  # wait with no known release still has to end inside the night.
  #
  # SO IS THE END OF THE RUN. The dispatch that started this wait passed the
  # run-end refusal before the wait began, and nothing after it reads that mark
  # again: the router grants on account state alone and ending the run touches
  # no marker, FIFO entry or lease. A wait that outlived its run therefore took
  # the next grant and launched a whole stage on a run its cost ceiling or its
  # stagnation bound had already ended, where the same WAIT before this loop
  # existed launched nothing. It is read on every turn after the deadline (a
  # wall-clock end of a run with no progress bound is also the deadline this
  # loop parks on, and that park is the cone the router expects), after every
  # sleep (so no `stage-wait` row lands after the end), and once more on a
  # grant, whose fresh lease is then given back.
  local key="$1" kind="$2" m="$3" ev="$4" bound="$5" hb="$6" dl="$7" stopfn="$8" endedfn="${9:-}"
  #
  # EVERY READING OF A TURN IS TAKEN WITHOUT A SUBSHELL: the marker's fields by
  # a builtin read, the time from the memory clock (`cc_clock_now_into`, anchored
  # here when nothing in this process anchored it yet), and the router's answer
  # by one `jq` that returns every cell the turn uses.
  local lin holder stall chunk now upto ready e d slp t seen req env verdict why basis rdy gnonce wgrp
  local rdl nm dg cells wreason wurg wres_has wres
  WAIT_LOOP_ENV=""
  cc_waiting_field_into lin "$m" '계보'
  cc_waiting_field_into holder "$m" '보유자'; holder="${holder//[[:space:]]/}"
  [ -n "${CC_CLOCK_EPOCH0:-}" ] || cc_clock_start
  while :; do
    if [ ! -f "$m" ]; then
      "$stopfn" "대기 표지가 사라졌다 — $key 는 기동하지 않는다"
      wait_drop "$m"; return 3
    fi
    if ! cc_effective_stall_into stall "$RUN_DIR"; then
      "$stopfn" "실효 정지 임계를 읽지 못해 대기를 이어 갈 수 없다 — $key 는 기동하지 않는다"
      wait_drop "$m"; return 3
    fi
    cc_wait_chunk_into chunk "$stall"
    cc_clock_now_into now
    cc_waiting_field_into upto "$m" '까지'; upto="${upto//[[:space:]]/}"
    wait_ready_at_into ready "$upto" "$now"
    stage_expected_duration_into e "$kind"
    if wait_past_deadline "$ready" "$e"; then
      d=$(deadline_epoch)
      basis="계보=$lin ready_at=$(wait_epoch_iso "$ready") 예상 소요=${e}초 마감=$(wait_epoch_iso "$d")"
      "$dl" "$(wait_epoch_iso "$ready")" "$basis" "$WAIT_LOOP_DEADLINE_RECOVERY" "$e"
      wait_drop "$m"; return 2
    fi
    if [ -n "$endedfn" ] && ! "$endedfn"; then
      "$stopfn" "런이 이미 종료됐다 — $key 는 기동하지 않는다"
      wait_drop "$m"; return 3
    fi
    slp=$chunk
    case "$upto" in
      ''|*[!0-9]*) ;;
      *) t=$(( upto - now )); if [ "$t" -gt 0 ] && [ "$t" -lt "$slp" ]; then slp=$t; fi ;;
    esac
    d=$(deadline_epoch)
    if [ -n "$d" ]; then
      t=$(( d - e - now )); if [ "$t" -gt 0 ] && [ "$t" -lt "$slp" ]; then slp=$t; fi
    fi
    [ "$slp" -ge 1 ] || slp=1
    sleep "$slp"
    if [ -n "$endedfn" ] && ! "$endedfn"; then
      "$stopfn" "런이 이미 종료됐다 — $key 는 기동하지 않는다"
      wait_drop "$m"; return 3
    fi
    # THE EVENT STAYS THE ORIGINAL ONE and `after_wait` is added beside it: the
    # router refuses an event it does not know.
    #
    # THE SEEN PASSES GO AS A STRING and are parsed here: a marker value that is
    # not a JSON array is sent as `[]`, so a damaged marker reads as no memory
    # instead of failing the request and ending the wait.
    cc_waiting_field_into seen "$m" '예비'
    # THE PIN RIDES EVERY QUESTION, this one included: a wait that asked again
    # without it would let the router grant the visual publish stage a lane
    # other than the one its first question was pinned to. So do the launch's
    # constraints the marker carries — `이관금지=1` asks with `no_migrate: true`,
    # `위임=1` with `limit_delegate: true` — read on every turn, so a marker the
    # waiter sets after a grant it could not use is honoured by the next one.
    wait_request_deadline_into rdl "$kind"
    cc_waiting_field_into nm "$m" '이관금지'; nm="${nm//[[:space:]]/}"
    cc_waiting_field_into dg "$m" '위임'; dg="${dg//[[:space:]]/}"
    req=$(jq -cn --arg run "$RUN_ID" --arg lin "$lin" --arg ev "$ev" --arg kind "$kind" \
            --arg bound "$bound" --argjson pid "${holder:-0}" \
            --argjson dl "$rdl" --arg seen "$seen" \
            --argjson pinf "$(kind_pin_request_json "$kind")" \
            --arg nm "$nm" \
            --arg dg "$dg" \
            '{run_id: $run, lineage: $lin, event: $ev, kind: $kind, holders: [$pid], after_wait: true,
              bound_account: (if $bound == "" then null else $bound end)}
             + (if $dl == null then {} else {deadline: $dl} end)
             + $pinf
             + (if $nm == "1" then {no_migrate: true} else {} end)
             + (if $dg == "1" then {limit_delegate: true} else {} end)
             + {reserve_seen: ([$seen | try fromjson catch null]
                               | if length == 1 and (.[0] | type) == "array" then .[0] else [] end)}') || {
      "$stopfn" "라우터 재질의 요청을 만들지 못했다 — $key 는 기동하지 않는다"
      wait_drop "$m"; return 3
    }
    # The driver's failed releases go back before each requery. The gate's
    # supervisor runs this loop too, without the driver's helpers, so the
    # sweep runs only where it is defined.
    if declare -F spawn_lease_retry_sweep >/dev/null 2>&1; then
      spawn_lease_retry_sweep
    fi
    if ! env=$(route_resolve "$req"); then
      "$stopfn" "계정 해석기가 멈췄다 — $key 는 기동하지 않는다"
      wait_drop "$m"; return 3
    fi
    # The cells: the verdict, the park reading `wait_router_why` gives, then for
    # a WAIT the release time, the group, the reason, the urgent mark, whether
    # `reserve_seen` is an array and that array. An answer `jq` cannot read
    # gives the cells of an empty answer, so it falls to the no-verdict arm.
    cells=$(jq -j '
      def raw: if type == "string" then . else tojson end;
      [ (.verdict // "" | raw),
        ("라우터 판정 \(.verdict // "-") \(.reason // "-")"
          + (if (.recovery // "") != "" then " — \(.recovery)" else "" end)),
        (.until_epoch | if type == "number" then floor | tostring else "-" end),
        (.group // "-" | raw),
        (.reason // "" | raw),
        (if .urgent == true then "1" else "" end),
        (if (.reserve_seen | type) == "array" then "1" else "" end),
        (if (.reserve_seen | type) == "array" then (.reserve_seen | tojson) else "" end) ]
      | map(sub("\n+$"; "")) | join("\u001f")' 2>/dev/null <<< "$env") || cells=''
    case "$cells" in
      *$'\037'*$'\037'*$'\037'*$'\037'*$'\037'*$'\037'*$'\037'*)
        verdict="${cells%%$'\037'*}"; cells="${cells#*$'\037'}"
        why="${cells%%$'\037'*}"; cells="${cells#*$'\037'}"
        upto="${cells%%$'\037'*}"; cells="${cells#*$'\037'}"
        wgrp="${cells%%$'\037'*}"; cells="${cells#*$'\037'}"
        wreason="${cells%%$'\037'*}"; cells="${cells#*$'\037'}"
        wurg="${cells%%$'\037'*}"; cells="${cells#*$'\037'}"
        wres_has="${cells%%$'\037'*}"; wres="${cells#*$'\037'}" ;;
      *)
        verdict=''; why='라우터 판정 미상'; upto='-'; wgrp='-'; wreason=''; wurg=''; wres_has=''; wres='' ;;
    esac
    case "$verdict" in
      GRANT)
        # The router may have granted across an end that landed while it was
        # resolving; the lease it just made is released, not left to expire.
        if [ -n "$endedfn" ] && ! "$endedfn"; then
          gnonce=$(printf '%s' "$env" | jq -r '.nonce // empty' 2>/dev/null || true)
          [ -z "$gnonce" ] || route_lease_release "$(run_pace_root)/leases" "$RUN_ID" "$lin" "$gnonce" >/dev/null 2>&1 || true
          "$stopfn" "런이 이미 종료됐다 — $key 는 부여를 받았지만 기동하지 않는다"
          wait_drop "$m"; return 3
        fi
        WAIT_LOOP_ENV=$env
        return 0 ;;
      WAIT)
        if ! "$hb" "$env"; then
          "$stopfn" "$why (stage-wait 행 기록 거부)"
          wait_drop "$m"; return 3
        fi
        cc_clock_now_into now
        wait_marker_set "$m" '갱신' "$now" '까지' "$upto" '그룹' "$wgrp" || true
        wait_fifo_follow "$m" "$lin" "$holder" "$wgrp" "$wreason" "$kind" "$wurg"
        # A WAIT without `reserve_seen` keeps the memory the marker already has.
        if [ "$wres_has" = "1" ]; then
          wait_marker_set "$m" '예비' "$wres" || true
        fi
        ;;
      PARK)
        if [ "$(printf '%s' "$env" | jq -r '.reason // ""' 2>/dev/null || true)" = "deadline" ]; then
          rdy=$(printf '%s' "$env" | jq -r '.ready_at | if type == "number" then floor | tostring else "" end' 2>/dev/null || true)
          d=$(deadline_epoch)
          basis="계보=$lin ready_at=$(wait_epoch_iso "$rdy") 예상 소요=${e}초 마감=$(wait_epoch_iso "$d")"
          "$dl" "$(wait_epoch_iso "$rdy")" "$basis" \
            "$(printf '%s' "$env" | jq -r '.recovery // ""' 2>/dev/null || true)"
          wait_drop "$m"; return 2
        fi
        "$stopfn" "$why"
        wait_drop "$m"; return 3 ;;
      *)
        "$stopfn" "라우터가 판정 없이 답했다 — $key 는 기동하지 않는다"
        wait_drop "$m"; return 3 ;;
    esac
  done
}

# 2 — RUN CYCLE BUDGET, the sum of the per-segment budgets. Both read
# REIMPL_CYCLE_CAP, which the gate reads too, so the three cannot drift apart.
# The cap does not depend on how many files a segment declares; the argument is
# kept so existing callers do not change, and is not read.
segment_cap() { printf '%s' "$REIMPL_CYCLE_CAP"; }

# Each segment may loop cap + 1 + RECHECK_ROUND_CAP times: the cap's
# implementation cycles, the first ladder step and its re-check, then one more
# step and re-check per re-check round the gate allows. A budget of only the
# cap would park the last segment's ladder on the run budget.
run_cycle_budget() {
  local total=0 seg repo files deps morder
  while IFS="$(printf '\t')" read -r seg repo files deps morder; do
    [ -n "$seg" ] || continue
    total=$(( total + $(segment_cap) + 1 + RECHECK_ROUND_CAP ))
  done < "$RUN_DIR/plan.tsv"
  printf '%s' "$total"
}

# Whether a segment other than $1 has not ended yet and holds a plan — the
# driver's reading of the router's re-plan clauses 1 and 3 (a sibling that has
# not ended, with an implement row carrying `plan_sha256` above the cited
# re-convergence row). The walk is serial, so every segment before $1 in
# `plan.tsv` already landed, parked or was skipped; a candidate is one after it
# that an earlier run did not land (`done.txt`) or leave at an open pull request
# (`skipped.txt`). A candidate not yet started has only its planned row and no
# plan to void: it takes its baseline when its own S4 starts, so the router puts
# it in no `replan_due[]` element and answers `재구현` for $1 on the same ledger.
# Called right after this segment's re-convergence row is written, so every
# implement row the ledger holds stands above that row.
segment_open_sibling() {
  local s="$1" seen=0 seg repo files deps morder
  while IFS="$(printf '\t')" read -r seg repo files deps morder; do
    [ -n "$seg" ] || continue
    if [ "$seg" = "$s" ]; then seen=1; continue; fi
    [ "$seen" = 1 ] || continue
    grep -qxF "$seg" "$RUN_DIR/done.txt" 2>/dev/null && continue
    grep -qxF "$seg" "$RUN_DIR/skipped.txt" 2>/dev/null && continue
    { run_section_rows 'stage-result' || true; } | { grep -F "| 세그먼트=$seg |" || true; } \
      | awk '/plan_sha256=/ && (/종류=implement( |$)/ || /\| 스테이지=S4 \|/) { b = 1 } END { exit (b ? 0 : 1) }' \
      && return 0
  done < "$RUN_DIR/plan.tsv"
  return 1
}

RUN_CYCLES=0
RUN_CYCLE_BUDGET=0
run_cycles_spend() { RUN_CYCLES=$(( RUN_CYCLES + ${1:-1} )); printf '%s' "$RUN_CYCLES"; }

# 3 — GENERATIONS. A re-plan is allowed; a run that keeps re-planning never lands
# anything, and this is where that stops being invisible. The `세대` field was a
# hardcoded 1, so the row said "generation" while measuring nothing.
generation_now() { cat "$RUN_DIR/generation" 2>/dev/null || printf '1'; }
generation_bump() {
  local g; g=$(( $(generation_now) + 1 ))
  printf '%s' "$g" > "$RUN_DIR/generation"
  printf '%s' "$g"
}

# 4 — FILE-SET ESCAPE. Two arms, not one. Inside a repository an escape refutes
# the premise the plan rests on, which is a CONE stop. ACROSS repositories it is
# something else entirely: a stage reached into a repository nobody authorized
# for it, so the run stops and the reach itself is recorded as an authorization
# event. The old "wave sibling" arm is gone — overlapping declared files are the
# designed normal now, and keeping that arm would park CORRECT plans.
#
# The cross-repository arm is judged on THIS RUN's other segment worktrees, not
# on anyone's main worktree. A main worktree is where a person works, and
# attributing their edits to a stage would park a whole run on someone else's
# afternoon — a false positive with the most expensive possible consequence. A
# sibling segment worktree has no such ambiguity: this run created it, and
# nothing but this run's stages should ever be writing there.
fileset_escape() {
  # fileset_escape <seg> <declared-csv> <worktree>
  local seg="$1" declared="$2" wt="$3" actual esc="" f cross=0 other op
  for other in $(cat "$RUN_DIR/started.txt" 2>/dev/null); do
    [ "$other" = "$seg" ] && continue
    op=$(wt_path "$other" 2>/dev/null) || continue
    [ -d "$op" ] || continue
    [ -n "$( cd "$op" && git status --porcelain 2>/dev/null )" ] && { cross=1; esc="$esc [$other]$op"; }
  done
  actual=$( cd "$wt" && git diff --name-only HEAD 2>/dev/null; cd "$wt" && git diff --name-only --cached 2>/dev/null )
  [ -n "$actual" ] || { [ "$cross" = "1" ] || return 0; }
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case ",$(printf '%s' "$declared" | tr -d ' '),"  in
      *",$(printf '%s' "$f" | tr -d ' '),"*) continue ;;
    esac
    esc="$esc $f"
  done <<EOF
$(printf '%s\n' "$actual" | sort -u)
EOF
  [ -n "$esc" ] || return 0
  # Both sets are written out. A row that names only the escape leaves the
  # reader unable to tell an over-narrow declaration from a stage that wandered.
  #
  # ALL THREE ARE UNBOUNDED, AND SO IS THE REASON HANDED TO `park`. They grow
  # together — a segment declaring twenty Korean paths makes the declared set,
  # the actual set and the escape list long at once — so bounding one of them
  # only moves which field carries the row over. `park` writes a `blocked` row of
  # its own, so its reason goes through the same bound rather than a different
  # one.
  local esc_v actual_csv esc_row
  esc_v=$(printf '%s' "$esc" | sed 's/^ //')
  actual_csv=$(printf '%s' "$actual" | tr '\n' ',' | sed 's/,$//')
  esc_row=$(declared_field_for_row "$seg" "$esc_v" escape)
  ledger_row 'segment' "id=$seg" "상태=park" \
    "선언 파일 집합=$(declared_field_for_row "$seg" "$declared")" \
    "실제 편집 집합=$(declared_field_for_row "$seg" "$actual_csv" actual)" \
    "이탈=$esc_row"
  if [ "$cross" = "1" ]; then
    ledger_row '자율 승인' "kind=citation" "결정=레포 간 파일 집합 이탈로 런 정지" \
      "기각된 대안=세그먼트만 park" "근거=인가되지 않은 레포에 손이 닿았다"
    park "$seg" run 무효화 "게이트 park" "레포 간 파일 집합 이탈: $esc_row"
  else
    park "$seg" cone 무효화 "게이트 park" "선언 밖 파일 편집: $esc_row"
  fi
  return 1
}

# ---------------------------------------------------------------------------
# S9 APPLY — the driver runs it, and that is the whole design of this stage.
#
# Unforgeability is a property of the EXECUTOR, not of the command. A stage that
# improvises can run the probe and then report whatever it likes; there must be
# no improvising surface anywhere near an irreversible act. So S9 is not a model
# dispatch — it is `sh -c` under the driver, with the command copied verbatim
# from a declaration a human approved.
#
# `terraform plan -detailed-exitcode` is the shape this is built around, and its
# exit 2 means OPPOSITE things before and after an apply — "changes pending"
# beforehand, "changes still pending" afterwards. So BOTH sides are probed and
# the four outcomes map one-to-one onto four dispositions:
#
#   pre = 불필요              nothing to do; skip the apply entirely
#   pre = 필요 → post = 불필요  converged, with a command 0; the only success
#   pre = 필요 → anything else  changes still pending after an apply ran — 적용 불명
#   any other pre              the probe itself failed; refuse before touching anything
#
# 불필요 and 필요 are the mapping `apply_probe_codes` reads: the values of the
# manifest's `적용 프로브 코드` row when one is frozen. Without a row only
# 불필요=0 is defined and there is no 필요 code, so any non-zero pre-probe is a
# pre-failure — a code no person chose never means "apply needed".
#
# The pre-probe is also the "did it even start" discriminator the retry rules
# needed. There are no retries here: an apply is a terminal act, and a second
# attempt after an unknown outcome is not a retry, it is a second apply.
# ---------------------------------------------------------------------------
MERGE_COMMIT=""

# THE TWO FORMS OF THE MANIFEST'S APPLY FIELDS. `한줄`: the run-wide
# `**적용 지점**` and `**적용 프로브**` lines hold the one command and probe of
# the run. `대상별`: both lines hold exactly the marker below, and every target
# carries its own `**적용 지점@<별칭>**` and `**적용 프로브@<별칭>**`. `섞임`,
# one line alone holding the marker, is refused by the manifest check.
#
# IN THE PER-TARGET FORM A READER CALLED WITHOUT AN ALIAS ANSWERS CLOSED. The
# marker is never handed out as a command or a probe, and an alias that could
# not be resolved never reads as "no apply": a value reader prints nothing and
# returns nonzero, a check fails, and a question about a run-bound probe is
# answered yes.
readonly APPLY_PER_TARGET='(대상별)'

# apply_manifest_form — `한줄`, `대상별` or `섞임`.
apply_manifest_form() {
  local __amf_f
  apply_manifest_form_into __amf_f
  printf '%s' "$__amf_f"
}

# apply_manifest_form_into <out-var> — `apply_manifest_form`, assigned to
# <out-var> with no subshell, for the readers a snapshot runs on every call.
apply_manifest_form_into() {
  local __amf_c __amf_p
  manifest_field_into __amf_c '요소' '적용 지점'
  manifest_field_into __amf_p '요소' '적용 프로브'
  if [ "$__amf_c" = "$APPLY_PER_TARGET" ] && [ "$__amf_p" = "$APPLY_PER_TARGET" ]; then printf -v "$1" '%s' '대상별'
  elif [ "$__amf_c" = "$APPLY_PER_TARGET" ] || [ "$__amf_p" = "$APPLY_PER_TARGET" ]; then printf -v "$1" '%s' '섞임'
  else printf -v "$1" '%s' '한줄'
  fi
}

# apply_manifest_value <alias> <적용 지점|적용 프로브> — the manifest's value as
# written, backticks included. One-line form: the run-wide line, whatever the
# alias. Per-target form: the alias's own line; an empty alias, a missing line
# or an empty value prints nothing and returns 1. The alias is compared as a
# string on both paths, never as a pattern, and reaches awk through the
# environment because `-v` would undo backslash escapes.
apply_manifest_value() {
  local al="$1" key="$2" v
  case "$(apply_manifest_form)" in
    한줄) manifest_field '요소' "$key"; return 0 ;;
    대상별) ;;
    *) return 1 ;;
  esac
  [ -n "$al" ] || return 1
  if manifest_memo_on; then
    manifest_memo_one_into v "F	요소	$key@${al}	"
  else
    v=$(AMV_PRE="**$key@$al**: " awk '
      $0 == "## 요소" { inb = 1; next }
      inb && /^## / { exit }
      inb && index($0, ENVIRON["AMV_PRE"]) == 1 { print substr($0, length(ENVIRON["AMV_PRE"]) + 1); exit }
    ' "$MANIFEST" </dev/null)
  fi
  case "$(apply_unquote "$v")" in ''|'(없음)'|'없음'|"$APPLY_PER_TARGET") return 1 ;; esac
  printf '%s\n' "$v"
}

# apply_alias_lines — `<키>@<별칭>` of every per-target apply line of `## 요소`,
# in file order, repeats and empty values included. Read from the file: the
# memo keeps only the first line of a key, and a repeat is what the manifest
# check looks for.
apply_alias_lines() {
  awk '
    $0 == "## 요소" { inb = 1; next }
    inb && /^## / { exit }
    inb && (index($0, "**적용 지점@") == 1 || index($0, "**적용 프로브@") == 1) {
      s = substr($0, 3); i = index(s, "**:")
      print (i > 0) ? substr(s, 1, i - 1) : s
    }
  ' "$MANIFEST" </dev/null
}

# apply_rows_of <row reader> [<alias>] — the reader's rows that speak for the
# alias, one per line: every row in the one-line form, the rows whose `대상` is
# the alias in the per-target form. Status 1 with nothing printed when the
# per-target form is asked without an alias, or the two forms are mixed.
apply_rows_of() {
  local al="${2:-}" rows row
  rows=$("$1")
  case "$(apply_manifest_form)" in
    한줄) [ -z "$rows" ] || printf '%s\n' "$rows"; return 0 ;;
    대상별) [ -n "$al" ] || return 1 ;;
    *) return 1 ;;
  esac
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    [ "$(manifest_row_fields "$row" '대상' 1)" != "$al" ] || printf '%s\n' "$row"
  done <<EOF
$rows
EOF
  return 0
}

# manifest_doc_file — the path of the manifest's design document, or nothing
# when the manifest names none or the file does not exist yet. The same two
# readings in the same order as `derive_paths_from_manifest`, made here from
# the manifest alone because the freeze check runs before any path is derived.
manifest_doc_file() {
  local doc base cg=""
  manifest_field_into doc '요소' '설계 문서'
  case "$doc" in ''|'(없음)') return 0 ;; esac
  manifest_hdr_field_into base 'origin-worktree'
  [ -z "$base" ] || dir_common_git_into cg "$base"
  if [ -n "$cg" ]; then
    run_dirname_into base "$cg"
    if [ -f "$base/$doc" ]; then printf '%s' "$base/$doc"; return 0; fi
  fi
  if [ -f "/$doc" ]; then printf '%s' "/$doc"; fi
  return 0
}

# apply_deploy_aliases [행만] — the aliases this run deploys, one per line in
# target row order: every target row whose `절단점` is 배포, and every target a
# slice of the design document raises to 배포. A slice without a readable
# cutpoint raises nothing, since its segment then reads the target row, and
# neither does a slice whose repository no target carries: it is not this run's
# target, so it has no apply here to count. No document, or one without the
# section, leaves the target rows alone. Status 1 with nothing printed when the
# section cannot be read — two declarations, an unclosed fence: the caller
# refuses instead of counting short. With `행만` the design document is not
# read at all and only the target rows count, so the status is always 0: the
# manifest check at every gate entry counts this way, because the document may
# change after the freeze and a slice it raises then stops only that segment's
# apply, not every gate verb of the run.
apply_deploy_aliases() {
  local doc="" rc=0 id al cut aliases raised=""
  target_aliases_into aliases
  [ "${1:-}" = "행만" ] || doc=$(manifest_doc_file)
  if [ -n "$doc" ]; then
    slicing_present "$doc" || rc=$?
    case "$rc" in
      0)
        while IFS= read -r id; do
          [ -n "$id" ] || continue
          [ "$(apply_unquote "$(slice_field "$doc" "$id" '절단점')")" = "배포" ] || continue
          al=$(alias_for_slug "$(slice_field "$doc" "$id" '레포' | tr -d '`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')" 2>/dev/null) || continue
          raised="$raised
$al"
        done <<EOF
$(slice_ids "$doc")
EOF
        ;;
      1) ;;
      *) return 1 ;;
    esac
  fi
  while IFS= read -r al; do
    [ -n "$al" ] || continue
    target_field_into cut "$al" '절단점'
    if [ "$cut" = "배포" ]; then printf '%s\n' "$al"; continue; fi
    case "$raised
" in *"
$al
"*) printf '%s\n' "$al" ;; esac
  done <<EOF
$aliases
EOF
  return 0
}

# apply_is_deploy_alias <alias> — status 0 when the alias deploys, and also
# when the deploy targets cannot be counted: not knowing is not "no".
apply_is_deploy_alias() {
  local list
  list=$(apply_deploy_aliases) || return 0
  case "
$list
" in *"
$1
"*) return 0 ;; esac
  return 1
}

# apply_manifest_form_check — manifest check 9's form half, run whoever the
# actor is. It reads the manifest alone; the deploy targets' completeness is
# `apply_deploy_complete_check`, which reads the design document only when the
# freeze check calls it.
apply_manifest_form_check() {
  local form lines line al aliases seen=""
  form=$(apply_manifest_form)
  [ "$form" != "섞임" ] \
    || die "적용 지점과 적용 프로브 가운데 한 줄만 ${APPLY_PER_TARGET} 입니다 — 둘 다 ${APPLY_PER_TARGET} 로 적거나 둘 다 값을 적습니다"
  lines=$(apply_alias_lines)
  if [ "$form" = "한줄" ]; then
    [ -z "$lines" ] \
      || die "적용 지점과 적용 프로브가 ${APPLY_PER_TARGET} 이 아닌데 별칭 줄이 있습니다: $(printf '%s' "$lines" | tr '\n' ',' | sed 's/,/, /g')"
    return 0
  fi
  [ "$(manifest_field '요소' '적용 주체')" = "파이프라인" ] \
    || die "적용 주체가 파이프라인이 아닌데 적용 지점과 적용 프로브가 ${APPLY_PER_TARGET} 입니다"
  target_aliases_into aliases
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    al=${line#*@}
    [ -n "$al" ] || die "별칭 줄에 별칭이 없습니다: $line"
    case "
$aliases
" in *"
$al
"*) ;; *) die "별칭 줄의 별칭(${al})이 ## 대상 의 별칭이 아닙니다: $line" ;; esac
    case "$seen
" in *"
$line
"*) die "같은 별칭 줄이 둘 이상입니다 — 하나만 받습니다: $line" ;; esac
    seen="$seen
$line"
  done <<EOF
$lines
EOF
  return 0
}

# apply_deploy_complete_check [행만] — every deploy target has what its apply
# reads: its own `적용 점검` row, and in the per-target form both of its value
# lines. The freeze check calls it in both forms and counts the deploy targets
# with the design document's slices; the manifest check calls it in the
# per-target form only, with `행만`, so it counts the target rows alone and
# never refuses for the document: a manifest frozen in the one-line form keeps
# passing as it did, and a document changed after the freeze stops only the
# apply of the segment it raised.
apply_deploy_complete_check() {
  local form deploys al key hint=""
  form=$(apply_manifest_form)
  deploys=$(apply_deploy_aliases "${1:-}") \
    || die "설계 문서의 구현 슬라이싱 선언을 읽을 수 없어 절단점이 배포인 대상을 셀 수 없습니다"
  [ "$form" = "대상별" ] \
    || hint=" — 배포 대상이 둘 이상이면 적용 지점과 적용 프로브를 ${APPLY_PER_TARGET} 로 적고 대상마다 적용 지점@<별칭>·적용 프로브@<별칭> 줄과 적용 점검 행을 둡니다"
  while IFS= read -r al; do
    [ -n "$al" ] || continue
    if [ "$form" = "대상별" ]; then
      for key in '적용 지점' '적용 프로브'; do
        apply_manifest_value "$al" "$key" >/dev/null \
          || die "대상 $al 의 절단점이 배포인데 $key@$al 줄이 없거나 비었습니다"
      done
    fi
    [ "$(manifest_row_fields "$(apply_check_row "$al")" '대상' 1)" = "$al" ] \
      || die "대상 $al 의 절단점이 배포인데 적용 점검 행이 없습니다$hint"
  done <<EOF
$deploys
EOF
  return 0
}

# Declaration first, manifest second. The per-slice declaration is the more
# specific statement, and a run that has one is a run whose author already
# answered this question per slice. <alias> is the segment's target, which the
# CALLER resolves: a router run has no `plan.tsv`, so a segment's alias cannot
# be read here. Status 1 with nothing printed when the per-target form holds no
# value for it.
apply_field() {
  local seg="$1" key="$2" al="${3:-}" v id
  if [ -n "${DOC:-}" ] && [ -f "${DOC:-}" ]; then
    for id in $(slice_ids "$DOC" 2>/dev/null); do
      [ "$id" = "$seg" ] || continue
      v=$(slice_field "$DOC" "$id" "$key"); [ -n "$v" ] && { printf '%s' "$v"; return 0; }
    done
  fi
  [ -n "$MANIFEST" ] || return 0
  case "$key" in
    '적용 명령') apply_manifest_value "$al" '적용 지점' ;;
    '적용 프로브') apply_manifest_value "$al" '적용 프로브' ;;
    '적용 주체') manifest_field '요소' '적용 주체' ;;
    '폭발 반경') printf '레포' ;;
    *)           printf '' ;;
  esac
}

# Backticks are the declaration's rendering, not part of the command.
apply_unquote() { printf '%s' "$1" | sed 's/^`//; s/`$//'; }

# apply_probe_cmd <segment> [<alias>] — the probe the segment's apply runs.
apply_probe_cmd() {
  local v
  v=$(apply_field "$1" '적용 프로브' "${2:-}") || return 1
  apply_unquote "$v"
}

# The apply runs in its OWN worktree pinned to the merge commit, never in the
# segment worktree: that tree holds the pre-merge branch, and applying from it
# would apply something the merge gate never approved.
apply_worktree() {
  local seg="$1" root p
  root=$(seg_root "$seg") || return 1
  p="$(dirname "$root")/$(basename "$root")${WORKTREE_INFIX}${SLUG}-${seg}-apply"
  printf '%s' "$p"
}

# THE RUN INFORMATION A PROBE RECEIVES. Every probe runs with these three
# variables set, by the driver's S9 and by the gate's apply supervisor and
# settlement alike, and the apply command itself receives none of them: the
# command is the target's deployment, and its environment is not this
# contract's to change. `CC_APPLY_RUN_ID` is the run executing the probe, also
# when it settles a segment an earlier run adopted or merged;
# `CC_APPLY_SEGMENT` is the segment id; `CC_APPLY_MERGE_COMMIT` is the full
# 40-character name of that segment's merge commit, which is also the HEAD of
# the worktree the probe runs in. A probe decides "is this run's merge
# deployed" from the merge commit or HEAD, never from a run id or a branch
# name: an adopted segment's branch carries the earlier run's id.
readonly APPLY_ENV_RUN_ID=CC_APPLY_RUN_ID
readonly APPLY_ENV_SEGMENT=CC_APPLY_SEGMENT
readonly APPLY_ENV_MERGE=CC_APPLY_MERGE_COMMIT

# apply_probe_head_ok <worktree> <merge commit> — prints the full name of the
# merge commit and returns 0 when it resolves in <worktree> and equals that
# worktree's HEAD; returns 1 with nothing printed otherwise (an empty argument,
# a missing worktree, a commit that does not resolve, another HEAD). A probe
# answer from a tree that is not the merge commit is no evidence about this
# run's apply, so a caller that gets 1 does not run the probe.
apply_probe_head_ok() {
  local wt="$1" m="$2" full head
  [ -n "$wt" ] && [ -n "$m" ] && [ -d "$wt" ] || return 1
  full=$(cd "$wt" && git rev-parse --verify --quiet "${m}^{commit}" 2>/dev/null) || return 1
  head=$(cd "$wt" && git rev-parse --verify --quiet HEAD 2>/dev/null) || return 1
  [ -n "$full" ] && [ "$full" = "$head" ] || return 1
  printf '%s' "$full"
}

apply_probe() {
  # apply_probe <worktree> <probe> <run id> <segment> <merge commit>
  # Echoes nothing; the CALLER reads the exit status, which is the whole point
  # of `-detailed-exitcode`. Swallowing it into a string would put a parser
  # between the tool and the decision. A worktree whose HEAD is not the merge
  # commit runs no probe and returns 1, a value no mapping accepts, so the
  # caller's verdict is 사전 실패 or 적용 불명; the caller calls
  # `apply_probe_head_ok` again to write 「HEAD 불일치」 into its observation.
  local wt="$1" cmd="$2" rid="${3:-}" seg="${4:-}" m="${5:-}" full
  full=$(apply_probe_head_ok "$wt" "$m") || return 1
  ( cd "$wt" && env "$APPLY_ENV_RUN_ID=$rid" "$APPLY_ENV_SEGMENT=$seg" "$APPLY_ENV_MERGE=$full" sh -c "$cmd" ) >/dev/null 2>&1
}

# The probe's exit-code mapping, frozen as the `## 인가` row
# `- \`적용 프로브 코드\` | 불필요=<n> | 필요=<n> | 프로브 sha256=<hex>`, with
# `대상=<별칭>` before `불필요` in the per-target form, at most one per alias.
#
# A VALUE IS 0–125, WRITTEN WITHOUT LEADING ZEROS, AND NEVER 1 OR 2. 1 is what a
# failed `cd`, a misused builtin under macOS `/bin/sh` and an unreadable file
# under `git diff --quiet --no-index` all exit with, so either meaning on 1
# turns a broken probe into an apply or a silent skip. 2 is what a `sh -c`
# syntax error, an I/O error of `grep`, `diff` or `cmp` and a misused dash
# builtin exit with, so 필요=2 reads a broken probe as "apply needed" and
# 불필요=2 reads it as a silent skip. 126 and 127 are "cannot execute" and "no
# such command", and 128 and up are signals or a tool's own usage error.
apply_code_value_ok() {
  case "$1" in ''|*[!0-9]*) return 1 ;; 0) return 0 ;; 0*) return 1 ;; esac
  [ "${#1}" -le 3 ] && [ "$1" -le 125 ] && [ "$1" != 1 ] && [ "$1" != 2 ]
}

# The digest of one probe string, as `apply_probe_cmd` returns it: the
# declaration with its backticks stripped and no trailing newline. The kickoff,
# the manifest check and the runtime comparison all measure these bytes.
apply_probe_sha() { printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; }

# apply_code_row_fields [<alias>] — `<불필요> <필요> <프로브 sha256>` of the one
# row of the alias, or status 1 when the row is absent, repeated or malformed,
# or the per-target form is asked without an alias. Prints nothing then.
apply_code_row_fields() {
  local rows row nu ne hx
  [ -n "${MANIFEST:-}" ] || return 1
  rows=$(apply_rows_of manifest_apply_code_rows "${1:-}") || return 1
  [ -n "$rows" ] || return 1
  case "$rows" in *"
"*) return 1 ;; esac
  row="$rows"
  nu=$(manifest_row_fields "$row" '불필요' 1)
  ne=$(manifest_row_fields "$row" '필요' 1)
  hx=$(manifest_row_fields "$row" '프로브 sha256' 1)
  apply_code_value_ok "$nu" && apply_code_value_ok "$ne" && [ "$nu" != "$ne" ] || return 1
  case "$hx" in *[!0-9a-f]*) return 1 ;; esac
  [ "${#hx}" = 64 ] || return 1
  printf '%s %s %s' "$nu" "$ne" "$hx"
}

# apply_code_row_check [<alias>] — manifest check 9's mapping half for one
# alias. No row passes (only 불필요=0 is defined, and any other pre-probe code
# refuses the apply); one well-formed row bound to that alias's own probe
# passes; anything else dies, because a broken row read as no row would refuse
# or skip where a person froze another meaning. The per-target form without an
# alias dies too: a row that names no target is bound to no probe.
apply_code_row_check() {
  local al="${1:-}" rows f hx want tag=""
  if [ "$(apply_manifest_form)" != "한줄" ]; then
    [ -n "$al" ] || die "적용 프로브 코드 행에 대상이 없습니다 — 적용 지점과 적용 프로브가 ${APPLY_PER_TARGET} 이면 행마다 대상=<별칭> 을 적습니다"
    tag="대상 $al: "
  fi
  rows=$(apply_rows_of manifest_apply_code_rows "$al") \
    || die "${tag}적용 프로브 코드 행을 읽을 수 없습니다"
  [ -n "$rows" ] || return 0
  case "$rows" in *"
"*) die "${tag}적용 프로브 코드 행이 둘 이상입니다 — 하나만 받습니다" ;; esac
  f=$(apply_code_row_fields "$al") \
    || die "${tag}적용 프로브 코드 행이 깨졌습니다 — 불필요·필요는 0–125 의 서로 다른 정수이고 1·2 가 아니며, 프로브 sha256 은 64자 소문자 hex 여야 합니다. 다시 킥오프로 5c 를 다시 답하십시오: $rows"
  hx="${f##* }"
  want=$(apply_probe_sha "$(apply_unquote "$(apply_manifest_value "$al" '적용 프로브')")")
  [ "$hx" = "$want" ] \
    || die "${tag}적용 프로브 코드 행의 프로브 sha256 이 매니페스트의 적용 프로브 바이트와 맞지 않습니다 (행 $hx, 프로브 $want)"
}

# apply_code_rows_check — `apply_code_row_check` over the whole manifest: once
# in the one-line form, once per row in the per-target form, where every row
# also has to name a `## 대상` alias.
apply_code_rows_check() {
  local row al aliases
  if [ "$(apply_manifest_form)" != "대상별" ]; then apply_code_row_check; return; fi
  target_aliases_into aliases
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    al=$(manifest_row_fields "$row" '대상' 1)
    [ -z "$al" ] || case "
$aliases
" in *"
$al
"*) ;; *) die "적용 프로브 코드 행의 대상(${al})이 ## 대상 의 별칭이 아닙니다" ;; esac
    apply_code_row_check "$al"
  done <<EOF
$(manifest_apply_code_rows)
EOF
  return 0
}

# apply_frozen_probe [<alias>] — the probe a kickoff froze for the alias,
# unquoted, read from the manifest alone. Status 1 with nothing printed when
# the pipeline does not run the apply or no probe is frozen; status 2 when the
# per-target form is asked without an alias or the two forms are mixed, which
# the two run-bound questions below answer closed.
apply_frozen_probe() {
  local probe
  [ -n "${MANIFEST:-}" ] || return 1
  [ "$(apply_unquote "$(manifest_field '요소' '적용 주체')")" = "파이프라인" ] || return 1
  if [ "$(apply_manifest_form)" != "한줄" ] && [ -z "${1:-}" ]; then return 2; fi
  probe=$(apply_manifest_value "${1:-}" '적용 프로브') || return 1
  probe=$(apply_unquote "$probe")
  case "$probe" in ''|'(없음)'|'없음') return 1 ;; esac
  printf '%s' "$probe"
}

# apply_probe_run_bound [<alias>] — status 0, printing the token, when the
# current MANIFEST's frozen probe is bound to a run: `apply_frozen_probe`
# prints one, and the unquoted probe string holds a run id of either
# grammar (`<8 digits>-<8 hex>` or `<yyyy>-<mm>-<dd>-<8 hex>`) with no hex
# character on either side. Any run's id counts. Only the manifest string is
# read — never the script it names, and never the design document's slice
# declaration — so every caller inside one re-kickoff gets the same answer
# from the same source manifest. Status 1 otherwise. The per-target form asked
# without an alias is bound: which probe is meant is not known, so it is never
# carried as one that names no run.
apply_probe_run_bound() {
  local probe tok prc=0
  probe=$(apply_frozen_probe "${1:-}") || prc=$?
  [ "$prc" != 2 ] || { printf '대상 별칭 없음'; return 0; }
  [ "$prc" = 0 ] || return 1
  tok=$(printf '%s\n' "$probe" | LC_ALL=C awk '{
    s = $0; off = 0
    while (match(substr(s, off + 1), /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]|[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]/)) {
      st = off + RSTART; len = RLENGTH
      b = (st > 1) ? substr(s, st - 1, 1) : ""; a = substr(s, st + len, 1)
      if (b !~ /[0-9a-f]/ && a !~ /[0-9a-f]/) { print substr(s, st, len); exit }
      off = st
    }
  }')
  [ -n "$tok" ] || return 1
  printf '%s' "$tok"
}

# apply_code_row_reask [<alias>] — status 0 when the current MANIFEST's mapping
# (that alias's, in the per-target form; asked without one, always) cannot be
# carried into a re-kickoff and 5c has to be asked again: the pipeline runs the
# apply, a probe is frozen, and the `적용 프로브 코드` row is absent or carries
# 2 in either value, or the probe is bound to a run (`apply_probe_run_bound`).
# Without a row only 불필요=0 is defined, so every needed apply would be
# refused before it runs; a row carrying 2 is one the manifest check refuses;
# a probe naming a run's id answers for that run and not for the next one. A
# second row is left to the manifest check's own refusal.
apply_code_row_reask() {
  local rows nu ne prc=0
  apply_frozen_probe "${1:-}" >/dev/null || prc=$?
  [ "$prc" != 2 ] || return 0
  [ "$prc" = 0 ] || return 1
  apply_probe_run_bound "${1:-}" >/dev/null && return 0
  rows=$(apply_rows_of manifest_apply_code_rows "${1:-}") || return 0
  [ -n "$rows" ] || return 0
  case "$rows" in *"
"*) return 1 ;; esac
  nu=$(manifest_row_fields "$rows" '불필요' 1)
  ne=$(manifest_row_fields "$rows" '필요' 1)
  [ "$nu" = 2 ] || [ "$ne" = 2 ]
}

# apply_probe_codes <probe> [<alias>] — `<불필요> <필요>` for the probe string
# the apply will actually run, by the alias's own row in the per-target form.
# That form asked without an alias prints nothing and returns 1, and every
# caller refuses on it: `0 -` would claim a row nobody looked up. Read from the
# manifest only, never through `apply_field`: the design document's slice
# declaration is written mid-run by a stage, and the mapping is what a person
# froze at kickoff. The row applies only to the probe whose bytes it was frozen
# against. A probe that hashes differently — a
# slice declaration naming another probe — is status 2 with
# `<행 해시> <프로브 해시>` printed, and the caller refuses before the pre-probe:
# reading it as no row would flip the verdict of a mapping like
# 불필요=21·필요=0, refusing an apply that is needed or skipping one that is
# not. No row prints `0 -`: 불필요 is 0 and no 필요 code is defined, so
# `apply_disposition` can only skip or refuse. A broken row is status 1, which
# the manifest check has already turned into a stop.
apply_probe_codes() {
  local probe="$1" al="${2:-}" rows f nu ne hx want
  [ -n "${MANIFEST:-}" ] || { printf '0 -'; return 0; }
  rows=$(apply_rows_of manifest_apply_code_rows "$al") || return 1
  [ -n "$rows" ] || { printf '0 -'; return 0; }
  f=$(apply_code_row_fields "$al") || return 1
  nu="${f%% *}"; f="${f#* }"; ne="${f%% *}"; hx="${f#* }"
  want=$(apply_probe_sha "$probe")
  [ "$hx" = "$want" ] || { printf '%s %s' "$hx" "$want"; return 2; }
  printf '%s %s' "$nu" "$ne"
}

# apply_disposition <불필요> <필요> <사전 프로브 rc> [<명령 rc> <사후 프로브 rc>]
# — the verdict of one apply: `건너뜀`, `수렴`, `사전 실패` or `적용 불명`. Pure,
# and shared by this driver's S9 and the gate's apply act, so the two cannot
# disagree about which exit codes mean what; both take the mapping from
# `apply_probe_codes`. Given the pre-probe alone it can already say `건너뜀`
# and `사전 실패`, the two verdicts that end an apply before the command runs;
# for a pre-probe of 「필요」 the answer is only final once both later codes are
# in, and anything short of a command 0 and a post-probe of 「불필요」 is
# `적용 불명`. A 필요 of `-` (no mapping row) is never matched, so a pre-probe
# other than 불필요 is `사전 실패`.
apply_disposition() {
  local nu="$1" ne="$2" pre="$3"
  if [ "$pre" = "$nu" ]; then printf '건너뜀'
  elif [ "$ne" != "-" ] && [ "$pre" = "$ne" ]; then
    if [ "${4:-}" = "0" ] && [ "${5:-}" = "$nu" ]; then printf '수렴'; else printf '적용 불명'; fi
  else printf '사전 실패'
  fi
}

# ---------------------------------------------------------------------------
# THE APPLY CHECK MODE (`cc-apply-check v1`). An entry script that carries the
# line `# cc-apply-check: v1` within its first 20 lines promises a check branch:
# with `CC_APPLY_CHECK` set to `kickoff` or `pre-apply` it only checks the
# premises its deployment steps rest on, writes nothing to the target, and ends
# 0 with `cc-apply-check: ok` as the last non-empty line of its standard
# output. At `kickoff` it may postpone a repository-relative file only the
# merge tree will hold with a `cc-apply-check: deferred <path>` line; at
# `pre-apply` such a line is a failure. The kickoff helper, the gate's apply
# supervisor and this driver's S9 all judge a check with `apply_check`, so the
# three cannot read the same evidence two ways.
# ---------------------------------------------------------------------------

# THE APPLY ENVIRONMENT. The kickoff check, the pre-apply check and the apply
# command itself (the gate's supervisor and S9) run through this one function:
# the caller's environment minus the pipeline's own variables and credentials.
# A check adds `CC_APPLY_CHECK=<stage>` and nothing else; the apply (`-`) adds
# nothing. Every other variable — PATH, HOME, the locale, a person's own
# deployment credentials — passes as the caller has it. The names removed live
# here and nowhere else.
# apply_env_exec <stage|-> <word>... — runs the words in that environment.
apply_env_exec() {
  local stage="$1" n
  shift
  local -a un=()
  while IFS= read -r n; do
    case "$n" in
      CC_PIPELINE_*|CC_GATE_*|CC_ORCH_*|CC_APPLY_*|CC_LIVENESS_DIR|CC_DETACH_OUT|CC_DETACH_ERR|GH_TOKEN|GITHUB_TOKEN|GH_CONFIG_DIR)
        un+=(-u "$n") ;;
    esac
  done <<EOF
$(compgen -e)
EOF
  if [ "$stage" = "-" ]; then
    env ${un[@]+"${un[@]}"} "$@"
  else
    env ${un[@]+"${un[@]}"} "CC_APPLY_CHECK=$stage" "$@"
  fi
}

# THE TIMED RUNNER, in perl because macOS has no `timeout`. The forked child
# calls setsid before it execs the command, so it holds no controlling
# terminal and leads a process group of its own; its standard input is
# /dev/null and its two streams go to the files named. The parent, still in
# the caller's session, waits up to the limit and then signals only the
# child's group: TERM, and KILL 5 seconds later if any member is left. It
# prints one line: `rc <n>`, `timeout`, or `nosession` when the child could not
# leave the session (the command did not run).
# Arguments: <seconds> <stdout file> <stderr file> <word>...
APPLY_TIMED_PL='use strict; use POSIX ();
my ($to, $out, $err, @cmd) = @ARGV;
pipe(my $r, my $w) or do { print "rc 1\n"; exit 0 };
my $pid = fork();
if (!defined $pid) { print "rc 1\n"; exit 0 }
if ($pid == 0) {
  close $r;
  open(STDIN, "<", "/dev/null"); open(STDOUT, ">", $out); open(STDERR, ">", $err);
  if (!defined(POSIX::setsid())) { syswrite($w, "S"); POSIX::_exit(126) }   # lint-bash-portability: disable=setsid
  exec { $cmd[0] } @cmd;
  syswrite($w, "E"); POSIX::_exit(127);
}
close $w;
my $m = ""; sysread($r, $m, 1); close $r;
if ($m eq "S") { waitpid($pid, 0); print "nosession\n"; exit 0 }
my $end = time + $to; my $st;
while (1) {
  my $k = waitpid($pid, POSIX::WNOHANG());
  if ($k == $pid) { $st = $?; last }
  last if time >= $end;
  select(undef, undef, undef, 0.1);
}
if (!defined $st) {
  kill("TERM", -$pid);
  my $g = time + 5;
  while (time < $g) { waitpid($pid, POSIX::WNOHANG()); last unless kill(0, -$pid); select(undef, undef, undef, 0.1) }
  kill("KILL", -$pid) if kill(0, -$pid);
  waitpid($pid, 0);
  print "timeout\n"; exit 0;
}
my $rc = ($st & 127) ? 128 + ($st & 127) : ($st >> 8);
print "rc $rc\n";'

# apply_timed_run <dir> <prefix> <stage|-|probe-env> <word>... — the timed
# runner in <dir>, its streams in `<prefix>.out` and `<prefix>.err`. The third
# argument picks the environment: a check stage or `-` goes through
# `apply_env_exec`; `probe-env` is the kickoff probe's, the caller's own
# environment with `CC_APPLY_CHECK` removed, the three run variables given in
# `APPLY_PROBE_ENV` (`NAME=value` words). Prints the runner's line, or
# `perl 없음` when there is no perl: then nothing ran.
APPLY_PROBE_ENV=()
apply_timed_run() {
  local dir="$1" pfx="$2" how="$3" secs
  shift 3
  secs="${CC_APPLY_CHECK_TIMEOUT_SECS:-120}"
  case "$secs" in ''|*[!0-9]*|0) secs=120 ;; esac
  command -v perl >/dev/null 2>&1 || { printf 'perl 없음\n'; return 0; }
  if [ "$how" = "probe-env" ]; then
    ( cd "$dir" 2>/dev/null || { printf 'rc 1\n'; exit 0; }
      env -u CC_APPLY_CHECK ${APPLY_PROBE_ENV[@]+"${APPLY_PROBE_ENV[@]}"} \
        perl -e "$APPLY_TIMED_PL" "$secs" "$pfx.out" "$pfx.err" "$@" )
  else
    ( cd "$dir" 2>/dev/null || { printf 'rc 1\n'; exit 0; }
      apply_env_exec "$how" perl -e "$APPLY_TIMED_PL" "$secs" "$pfx.out" "$pfx.err" "$@" )
  fi
}

# THE SECRET MASK, one copy for every line a person's script printed that a
# record carries (the gate's clause-execution gist, an apply check's
# evidence line). Each input line comes out masked:
#   (가) a word holding token, secret, password, passwd, apikey, api_key,
#        api-key, authorization, bearer or credential (any case), followed by
#        `=`, `:` or a space: the value after it, up to the next space,
#        quote or comma, becomes `[가림]`.
#   (나) a run of 20 or more of A-Za-z0-9_-+/=. holding a letter and a digit
#        becomes `[가림]` — hashes too; the whole output is in the file.
secret_mask() {
  LC_ALL=C awk '
    {
      s = $0
      kw = "(token|secret|password|passwd|apikey|api_key|api-key|authorization|bearer|credential)"
      out = ""
      while (1) {
        l = tolower(s)
        if (!match(l, kw "[A-Za-z0-9_.-]*(=|:| )[ ]*")) break
        pre = substr(s, 1, RSTART + RLENGTH - 1); rest = substr(s, RSTART + RLENGTH)
        if (match(rest, /^[^ \t"'"'"',]+/)) {
          v = substr(rest, 1, RLENGTH)
          if (tolower(v) ~ ("^[A-Za-z0-9_.-]*" kw)) { out = out pre; s = rest; continue }
          out = out pre "[가림]"; s = substr(rest, RLENGTH + 1)
        } else { out = out pre; s = rest }
      }
      s = out s
      out = ""
      while (match(s, /[A-Za-z0-9_+\/=.-][A-Za-z0-9_+\/=.-]*/)) {
        t = substr(s, RSTART, RLENGTH)
        out = out substr(s, 1, RSTART - 1)
        if (RLENGTH >= 20 && t ~ /[A-Za-z]/ && t ~ /[0-9]/) out = out "[가림]"; else out = out t
        s = substr(s, RSTART + RLENGTH)
      }
      print out s
    }'
}

# apply_line_clean [nomask] — one line on stdin, cleaned for a record: TAB, CR
# and every other control character become a space, a URL's
# `<user>:<password>@` becomes `***@`, the secret mask runs (not with
# `nomask`, which a deferred path a person checks takes), the ends are
# trimmed, and the line is cut inside 160 bytes on a UTF-8 character
# boundary. The cut always comes after the mask.
apply_line_clean() {
  local l
  l=$(LC_ALL=C tr '\000-\037\177' ' ' \
      | LC_ALL=C sed -E 's#([A-Za-z][A-Za-z0-9+.-]*://)[^/@ ]*:[^/@ ]*@#\1***@#g')
  if [ "${1:-}" != "nomask" ]; then l=$(printf '%s\n' "$l" | secret_mask); fi
  printf '%s\n' "$l" | LC_ALL=C awk '
    {
      s = $0; sub(/^ +/, "", s); sub(/ +$/, "", s)
      if (length(s) > 160) {
        for (i = 128; i < 192; i++) cont[sprintf("%c", i)] = 1
        n = 160
        while (n > 0 && (substr(s, n + 1, 1) in cont)) n--
        s = substr(s, 1, n)
      }
      printf "%s", s
    }'
}

# apply_failure_class <stderr file> [<exit code>] — `<type>\t<evidence line>`.
# The four types are the standard-error signals of a script that died on a
# start premise before it reached the target, checked in this order, the
# first type with a signal anywhere winning and its first matching line the
# evidence: a line can carry the 「참조 파일 부재」 signal and the
# 「비대화형 입력 요구」 one at once (`can't open /dev/tty`), so the latter is
# read first. A match is a fixed substring, ASCII case ignored. No match is
# `기타` with the last non-empty line. The evidence is cleaned by
# `apply_line_clean`. The signal list lives here and nowhere else; the time
# limit is not a type this function gives (`apply_check` writes it).
apply_failure_class() {
  local f="$1" code="${2:-}" r ty ev
  if [ -f "$f" ]; then
    r=$(LC_ALL=C awk -v code="$code" '
      BEGIN {
        T[1] = "비대화형 입력 요구"; S[1] = "/dev/tty|device not configured|no such device or address|inappropriate ioctl for device|terminal prompts disabled|eof when reading a line"
        T[2] = "미정의 변수";       S[2] = "unbound variable|parameter not set|parameter null or not set"
        T[3] = "모듈 부재";         S[3] = "modulenotfounderror|no module named|cannot find module|cannot load such file"
        T[4] = "참조 파일 부재";    S[4] = "no such file or directory|can" sprintf("%c", 39) "t open"
        for (t = 1; t <= 4; t++) { K[t] = split(S[t], G, "|"); for (j = 1; j <= K[t]; j++) SG[t, j] = G[j] }
        last = ""
      }
      {
        l = tolower($0)
        for (t = 1; t <= 4; t++) {
          if (t in H) continue
          for (j = 1; j <= K[t]; j++) if (index(l, SG[t, j]) > 0) { H[t] = $0; break }
          if (!(t in H) && t == 4 && code == "127" && index(l, "not found") > 0) H[t] = $0
        }
        if ($0 ~ /[^ \t\r]/) last = $0
      }
      END {
        for (t = 1; t <= 4; t++) if (t in H) { print T[t]; print H[t]; exit }
        print "기타"; print last
      }' "$f")
  else
    r="기타
"
  fi
  ty=$(printf '%s\n' "$r" | sed -n '1p')
  ev=$(printf '%s\n' "$r" | sed -n '2p' | apply_line_clean)
  printf '%s\t%s' "$ty" "$ev"
}

# apply_check_step <manifest> <command> — the one step a check runs. A command
# that joins steps with ` && ` outside single-quoted words takes the
# exception when one or more steps equal, word for word (count and values), a
# `근거 실행` shape bound on one of the manifest's `종료 절` rows, and exactly
# one step is left: that step is printed. Otherwise the command is printed as
# it is, and a command still holding `&&` is refused by the shape check.
apply_check_step() {
  local mf="$1" cmd="$2" shapes row st n=0 rest='' nrest=0 bad=0 sw
  case "$cmd" in *' && '*) ;; *) printf '%s' "$cmd"; return 0 ;; esac
  shapes=''
  if [ -n "$mf" ] && [ -f "$mf" ]; then
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      while IFS= read -r sw; do
        [ -n "$sw" ] && [ "$sw" != "-" ] || continue
        set -f; sw=$(printf '%s ' $sw); set +f
        shapes="${shapes}${sw% }
"
      done <<EOF
$(manifest_row_fields "$row" '근거 실행' 1)
EOF
    done <<EOF
$(grep -E '^- `종료 절`' "$mf" </dev/null 2>/dev/null || true)
EOF
  fi
  while IFS= read -r st; do
    n=$((n + 1))
    set -f; sw=$(printf '%s ' $st); set +f; sw="${sw% }"
    if [ -z "$sw" ]; then bad=1; continue; fi
    if [ -n "$shapes" ]; then
      case "
$shapes
" in *"
$sw
"*) continue ;; esac
    fi
    nrest=$((nrest + 1)); rest="$st"
  done <<EOF
$(printf '%s\n' "$cmd" | LC_ALL=C awk '{
    s = $0; q = 0; cur = ""
    for (i = 1; i <= length(s); i++) {
      c = substr(s, i, 1)
      if (c == sprintf("%c", 39)) q = !q
      if (!q && substr(s, i, 4) == " && ") { print cur; cur = ""; i += 3; continue }
      cur = cur c
    }
    print cur
  }')
EOF
  if [ "$bad" = 0 ] && [ "$nrest" = 1 ] && [ "$n" -gt 1 ]; then
    printf '%s' "$rest"
  else
    printf '%s' "$cmd"
  fi
}

# apply_check_shape <command> — `<kind>\t<path>` of the entry script the
# command calls, or status 1 (`꼴 거부`). The three shapes are
# `sh <path> [args]`, `bash <path> [args]` and `<path> [args]`. <path> is
# absolute (`abs`, the whole word), a home path behind `~/` or `$HOME/`
# (`home`, the rest after it), or repository-relative (`rel`); after the
# prefix it is one word of [A-Za-z0-9._/:=@%+,-], never starting with `-`,
# and a relative one holds no `..` component. The third shape's <path> holds
# a `/` (a bare name is looked up in PATH, so the file checked and the file
# run could differ) and does not start like `NAME=` (an assignment). Each
# argument is such a word, or a single-quoted word holding no `'` and joined
# to nothing outside its quotes. Anything else outside quotes — a shell
# operator, a redirection, `$(`, a backtick — is refused.
apply_check_shape() {
  local words w first path kind rest i=0 n
  words=$(printf '%s\n' "$1" | LC_ALL=C awk '{
      s = $0; L = length(s); q = 0; inw = 0; qw = 0; w = ""; sq = sprintf("%c", 39)
      for (i = 1; i <= L; i++) {
        c = substr(s, i, 1)
        if (q) {
          if (c == sq) { q = 0; nx = substr(s, i + 1, 1); if (nx != "" && nx != " ") exit 3; print "Q" w; w = ""; inw = 0 }
          else w = w c
          continue
        }
        if (c == " ") { if (inw) { print "U" w; w = ""; inw = 0 }; continue }
        if (c == sq) { if (inw) exit 3; q = 1; inw = 1; continue }
        if (c !~ /[A-Za-z0-9._\/:=@%+,~$-]/) exit 3
        inw = 1; w = w c
      }
      if (q) exit 3
      if (inw) print "U" w
    }') || return 1
  n=$(printf '%s\n' "$words" | grep -c . || true)
  [ "$n" -ge 1 ] || return 1
  first=$(printf '%s\n' "$words" | sed -n '1p')
  case "$first" in Ush|Ubash) path=$(printf '%s\n' "$words" | sed -n '2p'); i=2 ;; *) path="$first"; i=1 ;; esac
  case "$path" in U?*) path=${path#U} ;; *) return 1 ;; esac
  case "$path" in -*) return 1 ;; esac
  case "$path" in
    '~/'*)      kind=home; rest=${path#'~/'} ;;
    '$HOME/'*)  kind=home; rest=${path#'$HOME/'} ;;
    /*)         kind=abs;  rest=$path ;;
    *)          kind=rel;  rest=$path ;;
  esac
  [ -n "$rest" ] || return 1
  case "$rest" in *[!A-Za-z0-9._/:=@%+,-]*) return 1 ;; esac
  if [ "$i" = 1 ]; then
    case "$path" in */*) ;; *) return 1 ;; esac
    case "$path" in
      [A-Za-z_]*=*)
        case "${path%%=*}" in *[!A-Za-z0-9_]*) ;; *) return 1 ;; esac ;;
    esac
  fi
  if [ "$kind" = rel ]; then
    case "/$rest/" in */../*) return 1 ;; esac
  fi
  # Every other unquoted word is a plain word: `~` and `$` belong to the path
  # prefix alone.
  while IFS= read -r w; do
    case "$w" in U*) case "${w#U}" in *'~'*|*'$'*) return 1 ;; esac ;; esac
  done <<EOF
$(printf '%s\n' "$words" | sed -n "$((i + 1)),\$p")
EOF
  [ "$i" = 1 ] || case "$first" in U*'~'*|U*'$'*) return 1 ;; esac
  printf '%s\t%s' "$kind" "$rest"
}

# apply_check_resolve <tree> <kind> <rest> — the entry script's file path.
apply_check_resolve() {
  case "$2" in
    home) printf '%s/%s' "$HOME" "$3" ;;
    abs)  printf '%s' "$3" ;;
    *)    printf '%s/%s' "$1" "$3" ;;
  esac
}

# apply_check_marked <file> — the file exists and one of its first 20 lines is
# exactly the marker.
apply_check_marked() {
  [ -f "$1" ] || return 1
  [ "$(head -n 20 "$1" 2>/dev/null | grep -cFx '# cc-apply-check: v1')" -ge 1 ]
}

# apply_check <tree> <command> <kickoff|pre-apply> <prefix> [<entry sha256>]
# — one check of the command in <tree>; of a command joining clause steps
# with ` && `, the one step `apply_check_step` leaves against `$MANIFEST`.
# Lines `<name>\t<value>` on stdout: `점검` (통과·실패·꼴 거부·표지 없음·진입
# 불일치), on a failure `유형` and `근거`, `미룸` for each deferred path, and
# `진입` with the entry script's sha256 once it was measured. Status 0 only on
# `통과`. A refused shape or a missing marker runs nothing; at `pre-apply` an
# entry script whose bytes differ from <entry sha256> runs nothing either.
apply_check() {
  local tree="$1" cmd="$2" stage="$3" pfx="$4" want="${5:-}" sh kind rest file sha res rc
  local verdict ty='' ev='' cls last defer='' dl
  cmd=$(apply_check_step "${MANIFEST:-}" "$cmd")
  if ! sh=$(apply_check_shape "$cmd"); then
    printf '점검\t꼴 거부\n'; return 1
  fi
  kind=${sh%%	*}; rest=${sh#*	}
  file=$(apply_check_resolve "$tree" "$kind" "$rest")
  if ! apply_check_marked "$file"; then
    printf '점검\t표지 없음\n'; return 1
  fi
  sha=$(shasum -a 256 < "$file" | cut -d' ' -f1)
  if [ "$stage" = "pre-apply" ] && [ "$sha" != "$want" ]; then
    printf '점검\t진입 불일치\n진입\t%s\n' "$sha"; return 1
  fi
  mkdir -p "$(dirname "$pfx")" 2>/dev/null || true
  : > "$pfx.out"; : > "$pfx.err"
  res=$(apply_timed_run "$tree" "$pfx" "$stage" sh -c "$cmd")
  rc=''
  case "$res" in
    'rc '*) rc=${res#rc } ;;
    timeout) ty='시간 초과'; ev='120초 시간 제한에 걸렸다 — 입력을 기다렸을 수 있다' ;;
    nosession) ty='기타'; ev='세션 분리 실패 — 제어 터미널을 떼지 못해 실행하지 않았다' ;;
    *) ty='기타'; ev='perl 없음 — 새 세션과 시간 제한을 만들 수 없다' ;;
  esac
  dl=$(LC_ALL=C sed -n 's/^cc-apply-check: deferred //p' "$pfx.out" 2>/dev/null)
  verdict='실패'
  if [ -n "$rc" ]; then
    last=$(LC_ALL=C awk 'NF { l = $0 } END { print l }' "$pfx.out" 2>/dev/null)
    if [ "$rc" = 0 ] && [ "$last" = "cc-apply-check: ok" ] \
       && { [ "$stage" != "pre-apply" ] || [ -z "$dl" ]; }; then
      verdict='통과'
    else
      cls=$(apply_failure_class "$pfx.err" "$rc")
      ty=${cls%%	*}; ev=${cls#*	}
      if [ "$ty" = "기타" ]; then
        if [ "$stage" = "pre-apply" ] && [ -n "$dl" ]; then
          ev="미룸 $(printf '%s\n' "$dl" | sed -n '1p' | apply_line_clean) — 적용 직전 점검에서 미룬 파일"
        elif ! LC_ALL=C grep -q '[^[:space:]]' "$pfx.err" 2>/dev/null; then
          ev="표준 오류 없음 — 종료 코드 $rc"
        fi
      fi
    fi
  fi
  printf '점검\t%s\n' "$verdict"
  [ "$verdict" = '통과' ] || printf '유형\t%s\n근거\t%s\n' "$ty" "$ev"
  if [ -n "$dl" ]; then
    while IFS= read -r defer; do
      [ -n "$defer" ] || continue
      printf '미룸\t%s\n' "$(printf '%s\n' "$defer" | apply_line_clean nomask)"
    done <<EOF
$dl
EOF
  fi
  printf '진입\t%s\n' "$sha"
  [ "$verdict" = '통과' ]
}

# apply_check_value <lines> <name> — the first value of a `<name>\t<value>`
# line of `apply_check`'s output.
apply_check_value() {
  printf '%s\n' "$1" | awk -F'\t' -v k="$2" '$1 == k { print substr($0, length(k) + 2); exit }'
}

# apply_check_row [<alias>] — the `적용 점검` row that speaks for the alias, or
# nothing: the manifest's one row in the one-line form, the row whose `대상` is
# the alias in the per-target form. Status 1 when that form is asked without an
# alias.
apply_check_row() {
  local rows
  rows=$(apply_rows_of manifest_apply_check_rows "${1:-}") || return 1
  [ -z "$rows" ] || printf '%s\n' "${rows%%
*}"
}

# apply_check_row_check — manifest check 9's `적용 점검` half. A manifest whose
# pipeline runs the apply carries exactly one row in the one-line form, and in
# the per-target form at most one row per alias with one for every deploy
# target, the deploy targets counted from the target rows alone: this check
# runs at every gate entry and does not read the design document.
# `apply_check_row_fields_check` judges each row. A manifest whose apply is
# not the pipeline's ignores the rows.
apply_check_row_check() {
  local rows row al aliases seen=""
  [ "$(manifest_field '요소' '적용 주체')" = "파이프라인" ] || return 0
  rows=$(manifest_apply_check_rows)
  [ -n "$rows" ] || die "적용 주체가 파이프라인인데 적용 점검 행이 없습니다 — 킥오프 5c 의 적용 점검을 통과한 행이 있어야 동결합니다"
  if [ "$(apply_manifest_form)" = "대상별" ]; then
    target_aliases_into aliases
    while IFS= read -r row; do
      [ -n "$row" ] || continue
      al=$(manifest_row_fields "$row" '대상' 1)
      [ -n "$al" ] && case "
$aliases
" in *"
$al
"*) ;; *) false ;; esac || die "적용 점검 행의 대상(${al:-빈 값})이 ## 대상 의 별칭이 아닙니다"
      case "$seen
" in *"
$al
"*) die "대상 $al: 적용 점검 행이 둘 이상입니다 — 하나만 받습니다" ;; esac
      seen="$seen
$al"
      apply_check_row_fields_check "$row" "$al"
    done <<EOF
$rows
EOF
    apply_deploy_complete_check 행만
    return 0
  fi
  case "$rows" in *"
"*) die "적용 점검 행이 둘 이상입니다 — 하나만 받습니다" ;; esac
  apply_check_row_fields_check "$rows"
}

# apply_check_row_fields_check <row> [<alias>] — one `적용 점검` row says
# `결과=통과`, is bound to the present 적용 지점 and 적용 프로브 bytes of the alias
# (measured as `apply_probe_sha` does), names a `## 대상` alias, and carries a
# 40-hex `기준 커밋`, a decimal `미룸` and a 64-hex `진입 sha256`. The entry
# script itself is not read: this check runs again at every gate entry, and a
# wrapper edited after the freeze stops that segment's apply at its pre-apply
# check, not the whole run.
apply_check_row_fields_check() {
  local row="$1" tgt="${2:-}" v v_ok al ok=0 tag=""
  [ -z "$tgt" ] || tag="대상 $tgt: "
  [ "$(manifest_row_fields "$row" '결과' 1)" = "통과" ] \
    || die "${tag}적용 점검 행의 결과가 통과가 아닙니다: $row"
  v=$(manifest_row_fields "$row" '명령 sha256' 1)
  [ "$v" = "$(apply_probe_sha "$(apply_unquote "$(apply_manifest_value "$tgt" '적용 지점')")")" ] \
    || die "${tag}적용 점검 행의 명령 sha256 이 매니페스트의 적용 지점 바이트와 맞지 않습니다 — 적용 명령이 바뀌었으면 5c 의 적용 점검을 다시 돌립니다"
  v=$(manifest_row_fields "$row" '프로브 sha256' 1)
  [ "$v" = "$(apply_probe_sha "$(apply_unquote "$(apply_manifest_value "$tgt" '적용 프로브')")")" ] \
    || die "${tag}적용 점검 행의 프로브 sha256 이 매니페스트의 적용 프로브 바이트와 맞지 않습니다 — 적용 프로브가 바뀌었으면 5c 의 적용 점검을 다시 돌립니다"
  v=$(manifest_row_fields "$row" '대상' 1)
  while IFS= read -r al; do [ -n "$al" ] && [ "$al" = "$v" ] && ok=1; done <<EOF
$(target_aliases)
EOF
  [ "$ok" = 1 ] || die "적용 점검 행의 대상(${v:-빈 값})이 ## 대상 의 별칭이 아닙니다"
  v=$(manifest_row_fields "$row" '기준 커밋' 1)
  case "$v" in ''|*[!0-9a-f]*) v_ok=0 ;; *) v_ok=1 ;; esac
  [ "$v_ok" = 1 ] && [ "${#v}" -eq 40 ] || die "${tag}적용 점검 행의 기준 커밋이 40자 소문자 16진수가 아닙니다: ${v:-빈 값}"
  v=$(manifest_row_fields "$row" '미룸' 1)
  case "$v" in ''|*[!0-9]*) die "${tag}적용 점검 행의 미룸이 0 이상의 십진 정수가 아닙니다: ${v:-빈 값}" ;; esac
  v=$(manifest_row_fields "$row" '진입 sha256' 1)
  case "$v" in ''|*[!0-9a-f]*) v_ok=0 ;; *) v_ok=1 ;; esac
  [ "$v_ok" = 1 ] && [ "${#v}" -eq 64 ] || die "${tag}적용 점검 행의 진입 sha256 이 64자 소문자 16진수가 아닙니다: ${v:-빈 값}"
  return 0
}

# apply_check_entry_check [<manifest>] — the freeze check's two questions the
# manifest check does not ask. Every `적용 점검` row: an entry script at a home
# or absolute path (the shape a kickoff wrapper takes) exists and its sha256
# equals the row's `진입 sha256`. Every deploy target: it has its own row, in
# both forms. Called by the kickoff's check just before freezing, never by
# `check_manifest`. A manifest whose apply is not the pipeline's passes with
# nothing read.
apply_check_entry_check() {
  [ -z "${1:-}" ] || MANIFEST="$1"
  local row
  [ "$(manifest_field '요소' '적용 주체')" = "파이프라인" ] || return 0
  if [ "$(apply_manifest_form)" = "대상별" ]; then
    while IFS= read -r row; do
      [ -z "$row" ] || apply_check_entry_row_check "$row" "$(manifest_row_fields "$row" '대상' 1)"
    done <<EOF
$(manifest_apply_check_rows)
EOF
  else
    apply_check_entry_row_check "$(apply_check_row)"
  fi
  apply_deploy_complete_check
}

# apply_check_entry_row_check <row> [<alias>] — the entry script of the alias's
# 적용 지점 against one row. A repository-relative entry script passes with
# nothing read: no tree exists to resolve it in before the merge, and the
# pre-apply check compares it in the merge tree.
apply_check_entry_row_check() {
  local row="$1" al="${2:-}" cmd step sh kind rest file want have tag=""
  [ -z "$al" ] || tag="대상 $al: "
  cmd=$(apply_unquote "$(apply_manifest_value "$al" '적용 지점')")
  step=$(apply_check_step "${MANIFEST:-}" "$cmd" </dev/null)
  sh=$(apply_check_shape "$step") || die "${tag}적용 명령의 꼴이 적용 점검 계약에 맞지 않습니다 — 5c 에서 래퍼로 감싸고 점검을 다시 돌립니다: $cmd"
  kind=${sh%%	*}; rest=${sh#*	}
  [ "$kind" = rel ] && return 0
  file=$(apply_check_resolve "" "$kind" "$rest")
  [ -f "$file" ] || die "${tag}적용 명령의 진입 스크립트가 없습니다: $file — 5c 의 적용 점검을 다시 돌립니다"
  want=$(manifest_row_fields "$row" '진입 sha256' 1)
  have=$(shasum -a 256 < "$file" | cut -d' ' -f1)
  [ "$have" = "$want" ] \
    || die "${tag}적용 명령의 진입 스크립트 바이트가 적용 점검 행의 진입 sha256 과 다릅니다 (행 ${want:-없음}, 파일 $have) — 진입 스크립트를 고쳤으면 5c 의 적용 점검을 다시 돌립니다"
  return 0
}

# apply_seg_check_refusal <segment> <command> <actor> [<target alias>] — why a
# segment's apply is refused before its pre-probe because the kickoff never
# checked it, or nothing (status 1). Three cases: a slice whose own apply
# command is not the bytes the `적용 점검` row bound; a slice that makes the
# pipeline the apply's actor when the manifest does not (no check ran); a
# segment whose target is not the row's `대상` (the check ran in another
# target's tree). The gate passes the act's own target alias, which its apply
# precondition already ties to the segment row's `레포`: a router run has no
# `plan.tsv`, so `seg_alias` there always reads the home alias. Without the
# fourth argument the segment's target is `seg_alias` in the one-line form. In
# the per-target form the row is the alias's own, so no alias is a refusal, and
# so is an alias no row names: the checks ran in other targets' trees.
apply_seg_check_refusal() {
  local seg="$1" cmd="$2" actor="$3" tgt="${4:-}" row al want
  [ "$actor" = "파이프라인" ] || return 1
  if [ "$(manifest_field '요소' '적용 주체')" != "파이프라인" ]; then
    printf '슬라이스만 적용 주체를 파이프라인으로 선언해 킥오프 적용 점검을 받지 않았다'
    return 0
  fi
  if [ "$(apply_manifest_form)" != "한줄" ]; then
    [ -n "$tgt" ] || { printf '세그먼트 대상을 정할 수 없어 어느 적용 점검 행이 그 대상의 것인지 알 수 없다'; return 0; }
    row=$(apply_check_row "$tgt") || row=""
    if [ -z "$row" ]; then
      al=$(manifest_apply_check_rows | while IFS= read -r row; do manifest_row_fields "$row" '대상' 1; done \
        | awk '{ printf "%s%s", (NR > 1 ? ", " : ""), $0 }')
      [ -n "$al" ] || { printf '적용 점검 행이 없다'; return 0; }
      printf '세그먼트 대상(%s)이 적용 점검 행의 대상(%s)과 다르다 — 킥오프가 그 대상의 트리에서 점검하지 않았다' "$tgt" "$al"
      return 0
    fi
  fi
  row=$(apply_check_row "$tgt")
  [ -n "$row" ] || { printf '적용 점검 행이 없다'; return 0; }
  want=$(manifest_row_fields "$row" '명령 sha256' 1)
  if [ "$(apply_probe_sha "$cmd")" != "$want" ]; then
    printf '슬라이스의 적용 명령 sha256(%s)이 적용 점검 행의 명령 sha256(%s)과 다르다 — 킥오프에서 점검되지 않은 명령이다' "$(apply_probe_sha "$cmd")" "$want"
    return 0
  fi
  al=$(manifest_row_fields "$row" '대상' 1)
  [ -n "$tgt" ] || tgt=$(seg_alias "$seg" 2>/dev/null || true)
  if [ "$tgt" != "$al" ]; then
    printf '세그먼트 대상(%s)이 적용 점검 행의 대상(%s)과 다르다 — 킥오프가 그 대상의 트리에서 점검하지 않았다' "${tgt:-미상}" "$al"
    return 0
  fi
  return 1
}

# apply_check_park_text <lines> <prefix> — the observation a refused pre-apply
# check writes, the same at the gate and at S9.
apply_check_park_text() {
  local v; v=$(apply_check_value "$1" '점검')
  if [ "$v" = "실패" ]; then
    printf '적용 점검 실패 — %s: 「%s」 · 로그 %s — 명령을 실행하지 않았다' \
      "$(apply_check_value "$1" '유형')" "$(apply_check_value "$1" '근거')" "$2.err"
  else
    printf '적용 점검 %s — 명령을 실행하지 않았다' "$v"
  fi
}

# apply_check_judgment <lines> <prefix> — a failed pre-apply check whose type
# is one of the four start-premise types writes `<prefix>.judgment`, one TAB
# line: `적용 직전 점검 실패`, type, evidence, the check's stderr path. A
# refused shape, a missing marker, a moved entry script, `기타` and the time
# limit write nothing: a rerun on the same merge commit cannot fix the first
# three, `기타` carries no basis, and a time limit is not the signal of a
# script that died on a start premise.
apply_check_judgment() {
  local ty
  [ "$(apply_check_value "$1" '점검')" = "실패" ] || return 0
  ty=$(apply_check_value "$1" '유형')
  case "$ty" in '비대화형 입력 요구'|'미정의 변수'|'모듈 부재'|'참조 파일 부재') ;; *) return 0 ;; esac
  printf '적용 직전 점검 실패\t%s\t%s\t%s\n' "$ty" "$(apply_check_value "$1" '근거')" "$2.err" > "$2.judgment"
}

# apply_unknown_judgment <stderr file> <command rc> <post-probe rc> <필요> —
# an 적용 불명 whose command exited non-zero, whose post-probe still reads the
# 「필요」 code and whose stderr names one of the four types is read as the
# script dying on a start premise. Writes `<stderr without .err>.judgment`,
# one TAB line (`스크립트 자체 결함`, type, evidence, command rc, post-probe rc,
# stderr path), and prints `<type>\t<evidence>`; status 1 with nothing
# written otherwise. The ledger's `고칠 곳` is not touched: it is a closed list
# the target-stop predicate reads.
apply_unknown_judgment() {
  local err="$1" rc="$2" post="$3" ne="$4" cls ty ev
  [ "$rc" != "0" ] && [ "$ne" != "-" ] && [ "$post" = "$ne" ] || return 1
  cls=$(apply_failure_class "$err" "$rc")
  ty=${cls%%	*}; ev=${cls#*	}
  [ "$ty" != "기타" ] || return 1
  printf '스크립트 자체 결함\t%s\t%s\t%s\t%s\t%s\n' "$ty" "$ev" "$rc" "$post" "$err" > "${err%.err}.judgment" 2>/dev/null || return 1
  printf '%s\t%s' "$ty" "$ev"
}

# THE TARGET DEFECT JUDGMENT, shared by this driver's S9 and the gate's apply
# supervisor, so the two write the same three fields on the same evidence. The
# command exited 0 and the post-probe still reads the 「필요」 code: the command
# said it finished and the target says nothing changed, which is the target
# repository's to fix, not the run's.
readonly APPLY_TARGET_SIGNAL='종료 코드·사후 프로브 불일치'

apply_target_defect() {
  # apply_target_defect <필요> <명령 rc> <사후 프로브 rc>
  [ "$1" != "-" ] && [ "$2" = "0" ] && [ "$3" = "$1" ]
}

apply_target_judgment() {
  # apply_target_judgment — the three fields a target defect puts on its
  # `park 적용=불명` row, one per line.
  printf '%s\n' '고칠 곳=대상 레포' '판정 주체=게이트' "판정 신호=$APPLY_TARGET_SIGNAL"
}

apply_target_dependents() {
  # apply_target_dependents <segment> — the segments of ANOTHER repository
  # whose `선행` or `머지 순서` names <segment> or any other segment of the
  # same repository, read off the ledger's segment rows (the last value of
  # each field per segment). The dependency is on the target, not on the one
  # segment whose apply was judged: a later segment of the same target is
  # refused by the target stop and left `머지됨 적용=대기`, so a segment of
  # another repository that waits on it waits on the stopped target too. A
  # segment whose repository is not recorded counts as another's, and when
  # <segment>'s own repository is not recorded it alone stands for the target.
  [ -n "${LEDGER:-}" ] && [ -f "$LEDGER" ] || return 0
  awk -F'|' -v me="$1" '
    function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
    function fld(k,   i, p) {
      for (i = 2; i <= NF; i++) { p = trim($i); if (index(p, k "=") == 1) return substr(p, length(k) + 2) }
      return ""
    }
    index($0, "- `segment` ") == 1 {
      s = fld("id"); if (s == "") next
      if (!(s in SEEN)) { SEEN[s] = 1; n++; ID[n] = s }
      v = fld("레포"); if (v != "") REPO[s] = v
      v = fld("선행"); if (v != "") DEP[s] = v
      v = fld("머지 순서"); if (v != "") ORD[s] = v
    }
    END {
      MINE[me] = 1
      if (me in REPO) for (i = 1; i <= n; i++) if ((ID[i] in REPO) && REPO[ID[i]] == REPO[me]) MINE[ID[i]] = 1
      for (i = 1; i <= n; i++) {
        s = ID[i]; if (s in MINE) continue
        m = split(DEP[s] " " ORD[s], T, /[^A-Za-z0-9_.#-]+/)
        for (j = 1; j <= m; j++) if (T[j] != "" && (T[j] in MINE)) { print s; break }
      }
    }
  ' "$LEDGER"
}

apply_target_only_stop() {
  # apply_target_only_stop <segment> <radius> — a target defect stops only that
  # target's applies: the declared radius is not `런` and no segment of another
  # repository waits on this target (any of its segments). Otherwise the
  # radius stop stands as before.
  [ "$2" != "런" ] && [ -z "$(apply_target_dependents "$1")" ]
}

apply_target_stopped() {
  # apply_target_stopped <alias> — the segment holding the target stop of
  # <alias>, by the run-stops predicate run as a child: that file ends by
  # running its main, so it is never sourced.
  local d
  d=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  [ -n "${LEDGER:-}" ] && [ -f "$LEDGER" ] || return 1
  bash "$d/run-stops.sh" --predicate target-stop "$LEDGER" "$1" 2>/dev/null
}

# apply_seg_below_deploy <seg> <alias> — status 0 when the segment's cutpoint
# is known and is not exactly 배포, so the segment owes no pipeline apply,
# whatever its target's command reads. The cutpoint is the slice
# declaration's, else the target row's — the order the gate reads it in — and
# the gate's apply debt reads only exactly 배포 as owing one. A value outside
# the vocabulary, or none, decides nothing: status 1.
apply_seg_below_deploy() {
  local scut="" sci
  scut=$(apply_field "$1" '절단점' "$2" 2>/dev/null | tr -d '`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//') || scut=""
  [ -n "$scut" ] || [ -z "$2" ] || target_field_into scut "$2" '절단점'
  [ -n "$scut" ] && cutpoint_index_into sci "$scut" 2>/dev/null && [ "$scut" != 배포 ]
}

apply_stage() {
  local seg="$1" cmd actor radius wt root pre post rc acct al
  al=$(seg_alias "$seg" 2>/dev/null) || al=""
  cmd=$(apply_field "$seg" '적용 명령' "$al") || cmd=""
  cmd=$(apply_unquote "$cmd")
  if [ -z "$cmd" ] || [ "$cmd" = "(없음)" ]; then
    # No apply declared — unless the manifest holds a command per target and
    # this segment's target cannot be named or is one that deploys, and the
    # segment's own cutpoint does not already rule the apply out. Its command
    # then exists and was not read, and ending here would call the merge the
    # segment's end.
    [ -n "$MANIFEST" ] && [ "$(apply_manifest_form)" != "한줄" ] || return 0
    if [ -n "$al" ] && ! apply_is_deploy_alias "$al"; then return 0; fi
    ! apply_seg_below_deploy "$seg" "$al" || return 0
    park "$seg" act 막힘 "게이트 park" "대상(${al:-미상})의 적용 명령을 매니페스트에서 읽을 수 없다 — apply 를 실행하지 않는다"
    return 2
  fi

  actor=$(apply_field "$seg" '적용 주체')
  radius=$(apply_field "$seg" '폭발 반경'); [ -n "$radius" ] || radius='레포'

  # A handover, not a degradation. The pipeline finished at merge and the
  # command travels to the morning report as an opaque string — reporting a
  # command is not performing it, so no new authorization vocabulary is needed.
  # S9 spawns no CLI session, so no `.window` record exists for it and the
  # three window fields read `(미상)` — a stage-less row, spelled the same way.
  # `계정` is read before each row rather than inside it, so no row's argument
  # list grows a statement between it and whatever must follow it.
  if [ "$actor" != "파이프라인" ]; then
    acct=$(stage_account_of "S9-$seg")
    ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S9" "종료 코드=0" \
      "압축 창=$(stage_window_of "S9-$seg")" "레인=$(stage_lane_of "S9-$seg")" ${acct:+"계정=$acct"} "기록자=드라이버" \
      "아티팩트 술어 결과=0" "종단 부류=정상 완료" "관측=적용 주체가 사람 — 인계" \
      "실패 서명=$(failure_signature apply '정상 완료' - -)"
    report_append "적용 인계" "$seg — 사람이 실행할 명령: $cmd"
    return 0
  fi

  # A SEGMENT WHOSE CUTPOINT IS NOT 배포 HAS NO PIPELINE APPLY, whatever its
  # target's command reads (`apply_seg_below_deploy`). It stands after the
  # handover above, which the gate reports for any cutpoint.
  ! apply_seg_below_deploy "$seg" "$al" || return 0

  if ! authorized 배포; then
    park "$seg" act 막힘 "인가 한도" "권한 절단점이 배포를 인가하지 않음 — 명령은 보고서로 인계" "$cmd"
    report_append "적용 인계" "$seg — 미인가로 실행하지 않음, 사람이 실행할 명령: $cmd"
    return 0
  fi

  [ -n "$MERGE_COMMIT" ] || { park "$seg" act 막힘 "게이트 park" "머지 커밋을 고정할 수 없어 apply 를 시작하지 않는다"; return 2; }

  # A TARGET WHOSE APPLY IS STOPPED RUNS NO FURTHER APPLY. An earlier segment
  # of the same target ended its apply on a target defect, so the command is
  # not run against a target that said it finished and changed nothing. The
  # stop is an act-scope block naming the target, written before the command,
  # and the segment is not counted as landed. A radius stop wins over it: the
  # walk skips a segment inside a stopped radius before it reaches here. The
  # stopping segment itself is refused here too: this driver takes no rerun
  # answer, so the gate's exception for that segment's own rerun has no path
  # into it.
  local held
  if [ -n "$al" ] && held=$(apply_target_stopped "$al" | sed -n '1p') && [ -n "$held" ]; then
    ledger_row 'blocked' "대상=$al" "세그먼트=$seg" "스코프=act" "원인=막힘" \
      "사유=대상 적용 정지 $al" "관측=대상 $al 의 적용이 세그먼트 $held 의 대상 결함으로 멈춰 있다 — 명령을 실행하지 않는다" \
      "재개 명령=$cmd"
    report_append "보류" "$seg — [act/막힘] 대상 적용 정지 $al — 세그먼트 $held 의 대상 결함이 풀릴 때까지 적용하지 않는다"
    log "park: $seg (act/막힘 · 대상 적용 정지 $al)"
    spawn_lease_release_target "$seg"
    return 3
  fi

  # The probe and its mapping are settled before the apply worktree and the
  # `적용 준비` row exist, the order the gate's apply act reads them in, so a
  # refusal here leaves neither behind.
  local probe; probe=$(apply_probe_cmd "$seg" "$al") || probe=""
  if [ -z "$probe" ]; then
    park "$seg" act 막힘 "게이트 park" "적용 프로브가 없어 필요 여부를 판정할 수 없다 — apply 를 실행하지 않는다"
    return 2
  fi

  # The mapping is read once and handed to both verdicts, so the pre- and
  # post-probe are read against the same meaning.
  local codes nu ne map crc=0
  codes=$(apply_probe_codes "$probe" "$al") || crc=$?
  case "$crc" in
    0) ;;
    2) park "$seg" act 막힘 "게이트 park" "적용 프로브 코드 행의 프로브 sha256(${codes% *})이 실행할 적용 프로브의 sha256(${codes#* })과 맞지 않는다 — 사전 프로브도 apply 도 실행하지 않는다" "$cmd"
       return 2 ;;
    *) park "$seg" act 막힘 "게이트 park" "적용 프로브 코드 행을 읽을 수 없다 — apply 를 실행하지 않는다" "$cmd"
       return 2 ;;
  esac
  nu="${codes% *}"; ne="${codes#* }"; map="대응 불필요=${nu}·필요=${ne}"

  # A COMMAND THE KICKOFF NEVER CHECKED IS REFUSED HERE, in the place and shape
  # of the probe-hash refusal above: no worktree, no `적용 준비` row, no
  # `점검=` field (this is not a settlement entry).
  local ckr
  if ckr=$(apply_seg_check_refusal "$seg" "$cmd" "$actor" "$al"); then
    park "$seg" act 막힘 "게이트 park" "적용 점검 불일치 — ${ckr} — 사전 프로브도 apply 도 실행하지 않는다" "$cmd"
    return 2
  fi

  root=$(seg_root "$seg") || return 1
  wt=$(apply_worktree "$seg") || return 1
  if [ ! -d "$wt" ]; then
    ( cd "$root" && git worktree add --detach "$wt" "$MERGE_COMMIT" >/dev/null 2>&1 ) \
      || { park "$seg" act 막힘 "게이트 park" "apply 워크트리를 머지 커밋에 고정하지 못했다: $MERGE_COMMIT"; return 2; }
  fi
  ledger_row 'segment' "id=$seg" "상태=적용 준비" "워크트리=$wt" "고정 커밋=$MERGE_COMMIT" "적용 명령=$cmd"

  # A worktree left by an earlier attempt is reused without being pinned
  # again, so its HEAD may not be the merge commit: `apply_probe` runs no probe
  # there and the verdict below is 사전 실패 with 「HEAD 불일치」.
  apply_probe "$wt" "$probe" "$RUN_ID" "$seg" "$MERGE_COMMIT"; pre=$?
  acct=$(stage_account_of "S9-$seg")
  case "$(apply_disposition "$nu" "$ne" "$pre")" in
    건너뜀)
       ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S9" "종료 코드=0" \
         "압축 창=$(stage_window_of "S9-$seg")" "레인=$(stage_lane_of "S9-$seg")" ${acct:+"계정=$acct"} "기록자=드라이버" \
         "아티팩트 술어 결과=0" "종단 부류=정상 완료" "관측=사전 프로브 $pre ($map) — 적용할 변경 없음" \
         "실패 서명=$(failure_signature apply '정상 완료' - -)"
       apply_teardown "$seg" "$wt"
       return 0 ;;
    '사전 실패')
       # Anything that is not "no changes" or "changes pending" is the probe
       # itself failing. Refuse BEFORE touching anything: an apply whose need
       # could not be established is an apply with no evidence behind it.
       # The segment row gives the driver's ledger the end shape the gate's
       # apply leaves, so a later run reads a command that never ran as such.
       local nomap=""
       [ "$ne" = "-" ] && nomap=" — 적용 프로브 코드 행이 없어 필요 코드가 정의되지 않았다"
       apply_probe_head_ok "$wt" "$MERGE_COMMIT" >/dev/null \
         || nomap="${nomap} — HEAD 불일치: 워크트리 HEAD 가 머지 커밋 $MERGE_COMMIT 이 아니어서 프로브를 돌리지 않았다"
       ledger_row 'segment' "id=$seg" "상태=park" "적용=사전 실패" "워크트리=$wt" "고정 커밋=$MERGE_COMMIT"
       park "$seg" act 막힘 "게이트 park" "사전 프로브 실패(exit $pre, $map)${nomap} — 아무것도 건드리기 전에 거부한다" "$cmd"
       return 2 ;;
  esac

  # The verification scripts are copied and compared by the same function the
  # gate's supervisor calls, so the two apply executors refuse alike.
  local vsw
  if [ -n "$al" ] && ! vsw=$(apply_verify_scripts_stage "$al" "$wt" "$MERGE_COMMIT"); then
    ledger_row 'segment' "id=$seg" "상태=park" "적용=사전 실패" "워크트리=$wt" "고정 커밋=$MERGE_COMMIT"
    park "$seg" act 막힘 "게이트 park" "적용 사전 실패(확인 스크립트 해시 불일치) — $vsw — 명령을 실행하지 않았다" "$cmd"
    apply_teardown "$seg" "$wt"
    return 2
  fi

  # THE PRE-APPLY CHECK, when the kickoff checked the command: the command's
  # check mode once in the merge-commit worktree, after the verification
  # scripts are in place. Anything but 통과 runs no command; the segment row
  # carries `점검=<결과>`, and this driver takes no settlement answer, so the
  # park is final here.
  local ckrow ckout ckv ckpfx="$RUN_DIR/log/S9-$seg.check"
  ckrow=$(apply_check_row "$al") || ckrow=""
  if [ -n "$ckrow" ]; then
    ckout=$(apply_check "$wt" "$cmd" pre-apply "$ckpfx" "$(manifest_row_fields "$ckrow" '진입 sha256' 1)")
    ckv=$(apply_check_value "$ckout" '점검')
    if [ "$ckv" != "통과" ]; then
      ledger_row 'segment' "id=$seg" "상태=park" "적용=사전 실패" "점검=$ckv" "워크트리=$wt" "고정 커밋=$MERGE_COMMIT"
      park "$seg" act 막힘 "게이트 park" "$(apply_check_park_text "$ckout" "$ckpfx")" "$cmd"
      report_append "보류" "$seg — 적용 직전 점검 $ckv 로 적용 명령을 실행하지 않았다"
      apply_teardown "$seg" "$wt"
      return 2
    fi
  fi

  log "$seg: S9 apply 실행 (재시도 없음) — $cmd"
  : >"$RUN_DIR/log/S9-$seg.out"; : >"$RUN_DIR/log/S9-$seg.err"
  ( cd "$wt" && apply_env_exec - sh -c "$cmd" ) >"$RUN_DIR/log/S9-$seg.out" 2>"$RUN_DIR/log/S9-$seg.err"; rc=$?

  # A command that moved the worktree's HEAD leaves no tree the post-probe can
  # answer for: no probe runs, and the outcome is 적용 불명 with 「HEAD 불일치」.
  local headx=""
  apply_probe "$wt" "$probe" "$RUN_ID" "$seg" "$MERGE_COMMIT"; post=$?
  apply_probe_head_ok "$wt" "$MERGE_COMMIT" >/dev/null || headx=", HEAD 불일치 — 사후 프로브를 돌리지 않았다"
  acct=$(stage_account_of "S9-$seg")
  if [ "$(apply_disposition "$nu" "$ne" "$pre" "$rc" "$post")" = "수렴" ]; then
    # A target with `확인 스크립트` rows gets the converged segment row the
    # gate's supervisor writes, with the three evidence fields when the copies
    # still hold their kickoff bytes and the row stays under the cap.
    if [ -n "$al" ] && [ -n "$(verify_script_pairs "$al")" ]; then
      local -a evf=() sgf=()
      local evl
      while IFS= read -r evl; do
        [ -n "$evl" ] && evf+=("$evl")
      done <<EOF
$(apply_verify_scripts_fields "$al" "$wt" "$RUN_DIR/log/S9-$seg.out" "$cmd")
EOF
      sgf=("id=$seg" "상태=완료" "워크트리=$wt" "고정 커밋=$MERGE_COMMIT" "머지 커밋=$MERGE_COMMIT" "적용=수렴")
      if [ "${#evf[@]}" -gt 0 ] \
         && [ "$(run_row_bytes_of_body "$(run_row_body 'segment' "${sgf[@]}" "${evf[@]}")")" -gt "$RUN_ROW_MAX" ]; then
        warn "적용 근거 필드를 쓰지 않습니다 — 세 필드를 더한 $seg 의 수렴 행이 행 상한 ${RUN_ROW_MAX} 바이트를 넘습니다"
        evf=()
      fi
      ledger_row 'segment' "${sgf[@]}" ${evf[@]+"${evf[@]}"}
    fi
    ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S9" "종료 코드=0" \
      "압축 창=$(stage_window_of "S9-$seg")" "레인=$(stage_lane_of "S9-$seg")" ${acct:+"계정=$acct"} "기록자=드라이버" \
      "아티팩트 술어 결과=0" "종단 부류=정상 완료" "관측=사전 $pre → 사후 $post ($map), 수렴" \
      "실패 서명=$(failure_signature apply '정상 완료' - -)"
    apply_teardown "$seg" "$wt"
    return 0
  fi

  # 적용 불명. The state the next irreversible act would transform cannot be
  # judged, so the stop is the DECLARED blast radius — and the worktree stays.
  # A normal teardown here would delete the only reproduction of a half-applied
  # state, which is the one artifact a person will need in the morning.
  ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S9" "종료 코드=$rc" \
    "압축 창=$(stage_window_of "S9-$seg")" "레인=$(stage_lane_of "S9-$seg")" ${acct:+"계정=$acct"} "기록자=드라이버" \
    "아티팩트 술어 결과=1" "종단 부류=적용 불명" "관측=사전 $pre → 사후 $post ($map)${headx}" \
    "실패 서명=$(failure_signature apply '적용 불명' - -)"
  # A TARGET DEFECT STOPS ONLY THAT TARGET. The command exited 0 and the
  # post-probe still reads 「필요」: the segment park row carries the gate's
  # judgment and the target's alias, which is what the target-stop predicate
  # reads, and when the radius is not `런` and no other repository's segment
  # waits on this target, the run goes on without a radius stop. Every other
  # unknown outcome keeps the radius stop.
  if [ -n "$al" ] && apply_target_defect "$ne" "$rc" "$post" && apply_target_only_stop "$seg" "$radius"; then
    local -a tfx=(); local l
    while IFS= read -r l; do [ -z "$l" ] || tfx+=("$l"); done <<EOF
$(apply_target_judgment)
EOF
    ledger_row 'segment' "id=$seg" "상태=park" "적용=불명" "워크트리=$wt" "고정 커밋=$MERGE_COMMIT" \
      "${tfx[@]}" "대상=$al"
    park "$seg" act 불명 "게이트 park" "적용 불명 — 명령 exit 0 · 사후 프로브 $post(필요) — 대상 $al 의 적용만 멈춘다, 워크트리 보존: $wt" "$cmd" \
      "" "" "" "" "" "대상 레포"
    report_append "사람 대조 필요" "$seg — 대상 $al 의 결함으로 apply 결과 불명. 같은 대상의 적용만 멈췄고 워크트리 $wt 를 보존했다"
    return 3
  fi
  # A command that died on a start premise before it reached the target: the
  # judgment file is written and the same reading rides on the park
  # observation and the report line. No recommendation — this driver takes no
  # settlement answer.
  local sjx="" sj
  if sj=$(apply_unknown_judgment "$RUN_DIR/log/S9-$seg.err" "$rc" "$post" "$ne"); then
    sjx=" · 스크립트 자체 결함 추정 — ${sj%%	*}: 「${sj#*	}」"
  fi
  ledger_row 'segment' "id=$seg" "상태=park" "적용=불명" "워크트리=$wt" "고정 커밋=$MERGE_COMMIT"
  park "$seg" run 불명 "게이트 park" "적용 불명${headx} — 폭발 반경 '$radius' 정지, 워크트리 보존: $wt${sjx}" "$cmd"
  report_append "사람 대조 필요" "$seg — apply 결과 불명, 반경 $radius. 워크트리 $wt 를 보존했다${sjx}"
  APPLY_PARKED_RADIUS="$radius"
  return 1
}

# Only a CONVERGED apply gives its worktree back. Failure keeps it.
apply_teardown() {
  local seg="$1" wt="$2" root
  root=$(seg_root "$seg") || return 0
  ( cd "$root" && git worktree remove "$wt" >/dev/null 2>&1 && git worktree prune >/dev/null 2>&1 ) || true
}

APPLY_PARKED_RADIUS=""

# ---------------------------------------------------------------------------
# Judgment calls. Wired, stubbed. Each is a single foreground `-p` with a fixed
# prompt file and a `--json-schema` return contract; the schema is what makes
# the return machine-readable without parsing prose.
# ---------------------------------------------------------------------------
PROMPT_DIR="$ORCH_DIR/prompts"

readonly JUDGMENTS="segment-plan triage redesign-impact preauth-judge rekick-branch attention-review"

# THE CLAUDE DESIGN TOOLS ARE REFUSED TO EVERY JUDGMENT CALL. A judgment call
# runs with no `--settings`, so the stage settings' deny list does not reach it;
# the names go on the call line itself, for all six names alike.
readonly CLAUDE_DESIGN_TOOLS="DesignSync Artifact ArtifactComments ArtifactData"

judgment_call() {
  # judgment_call <name> <input-file> [<output-file> [<prefix>...]] — prompt and
  # schema are found by convention: <name>.md and <name>.schema.json beside this
  # script. The output file defaults to `$RUN_DIR/log/judge-<name>.json`, which
  # every call of one name overwrites; a caller that keeps one result per input
  # names its own. The prefix is a command the CLI call runs under (the gate's
  # deadline wrapper); without one the call runs as it always has.
  local name="$1" input="$2" out="${3:-}"
  shift 2
  [ "$#" -gt 0 ] && shift
  case " $JUDGMENTS " in
    *" $name "*) : ;;
    *) warn "판단 호출 이름이 어휘 밖: $name"; return 1 ;;
  esac
  local prompt="$PROMPT_DIR/$name.md" schema="$PROMPT_DIR/$name.schema.json"
  [ -n "$out" ] || out="$RUN_DIR/log/judge-$name.json"
  # THE PRE-AUTHORIZATION JUDGMENT GETS NO TOOLS AND LEAVES NO SESSION. Its input
  # carries an argv a stage assembled, so a call that could run a tool is a call
  # that argv could steer; every other judgment keeps the flags it always had.
  # The rekick branch judgment is the same case: its input carries review report
  # text no ledger row pins, verbatim.
  #
  # The run-end attention seat reads stage prose and transcript text verbatim,
  # so it gets the same two flags and a spending cap besides: it runs after the
  # run ended, outside every cost boundary the run had.
  local extra=()
  case "$name" in
    preauth-judge|rekick-branch) extra=(--tools "" --no-session-persistence) ;;
    attention-review) extra=(--tools "" --no-session-persistence --max-budget-usd 2) ;;
  esac

  [ -f "$prompt" ] || { warn "판단 호출 프롬프트 부재: $prompt"; return 1; }
  [ -f "$schema" ] || { warn "판단 호출 스키마 부재: $schema"; return 1; }

  # The call's name is its kind in the effort table. There is no stream here,
  # only the one result object, so the served model is read from its
  # `modelUsage` keys — a single-turn call spawns no team to muddy them.
  # The cache lifetime is set in a subshell around the call, not by an `env`
  # prefix: the prefix may be a shell function, and the caller's environment
  # must not keep the value.
  local effort
  effort=$(stage_effort_of "$name")
  ( stage_cache_ttl_env
    stage_cache_keepalive_env "$name"
    "$@" "$CLI_BIN" -p "$(cat "$prompt")

--- INPUT ---
$(cat "$input")" \
      --json-schema "$(cat "$schema")" --output-format json --strict-mcp-config \
      --disallowedTools $CLAUDE_DESIGN_TOOLS \
      ${extra[@]+"${extra[@]}"} \
      $(stage_launch_flags "$name") ) \
    > "$out" 2>/dev/null || { warn "판단 호출 실패: $name"; return 1; }
  local served
  served=$(jq -r '(.modelUsage // {}) | keys | map(sub("\\[.*$"; "")) | unique | join(",")' "$out" 2>/dev/null || true)
  log "판단 호출 $name — effort=${effort:--} 서빙 모델=${served:-(미상)}"

  # The schema is enforced only on a SUCCESSFUL termination — a turn-exhausted
  # run carries a null result and says nothing about the judgment. Classify the
  # termination before reading the payload, and read the already-parsed object
  # rather than re-decoding the string form of the same thing.
  local subtype
  subtype=$(jq -r '.subtype // "unknown"' "$out" 2>/dev/null || printf 'unknown')
  if [ "$subtype" != "success" ]; then
    warn "판단 호출 비성공 종단: $name subtype=$subtype — 스키마가 단언되지 않음"
    return 1
  fi
  jq -e '.structured_output' "$out" >/dev/null 2>&1 || { warn "판단 호출 구조화 출력 부재: $name"; return 1; }
  printf '%s' "$out"
}

judgment_result() { jq -c '.structured_output' "$1"; }

# ---------------------------------------------------------------------------
# Self-check — the mode the test harness and a sanitized-PATH CI leg run.
# ---------------------------------------------------------------------------
self_check() {
  # Two classes of fact, checked in two different ways.
  #
  #   A — seam-driven selection. Verifiable on ANY runner by injecting
  #       CC_CMDS_ORCH_HOST_OS, because what is being checked is which source
  #       the driver picks and whether the refusal fires, not whether the picked
  #       binary exists here.
  #   B — claims that need a real darwin kernel. Checked only when running
  #       NATIVELY on darwin; elsewhere they are reported as the macOS leg's
  #       job rather than silently passing or noisily failing.
  local fails=0 native
  native=$(uname -s)
  printf 'bash: %s\n' "$BASH_VERSION"
  printf 'PATH: %s\n' "$PATH"
  printf 'locale: LC_CTYPE=%s LC_COLLATE=%s (%s=%s, locale -a 후보 %s개)\n' \
    "${LC_CTYPE:-unset}" "${LC_COLLATE:-unset}" "${ORCH_LOCALE_SOURCE:-미해결}" \
    "${ORCH_UTF8_LOCALE:-없음}" "$(locale -a 2>/dev/null | grep -c . || printf 0)"
  printf 'awk: %s\n' "$(awk --version 2>&1 | sed -n '1p' || printf 'unknown')"
  # The reason this is printed rather than merely set: the failure it guards
  # against is silent non-matching, so the only way a reader learns which
  # interpreter and locale a run actually got is to see them.
  if [ -n "$(printf '한글\n' | awk '/^한글$/{print "hit"}')" ]; then
    printf 'ok   awk 멀티바이트 정규식 일치\n'
  else
    printf 'FAIL awk 가 멀티바이트 정규식을 일치시키지 못함 — 한국어 어휘 비교가 조용히 실패한다\n'
    fails=$((fails + 1))
  fi
  if [ "$(printf '한글\n' | awk -v k=한글 '$0==k{print "hit"}')" = "hit" ]; then
    printf 'ok   awk 멀티바이트 -v 대입 일치\n'
  else
    printf 'FAIL awk 가 멀티바이트 -v 대입을 잃는다 — 필드 조회가 조용히 빈 값을 낸다\n'
    fails=$((fails + 1))
  fi
  printf 'host: seam=%s native=%s\n' "$ORCH_HOST_OS" "$native"

  # --- platform-independent tooling ---------------------------------------
  for t in git awk sed grep shasum ps date; do
    if command -v "$t" >/dev/null 2>&1; then printf 'ok   %s -> %s\n' "$t" "$(command -v "$t")"
    else printf 'FAIL %s missing\n' "$t"; fails=$((fails + 1)); fi
  done

  # --- A: selection and refusal -------------------------------------------
  if platform_supported; then
    printf 'ok   플랫폼 지원 분기 선택 (darwin)\n'
    if [ -n "$(lock_tool)" ]; then printf 'ok   잠금 소스 선택 -> %s\n' "$(lock_tool)"
    else printf 'FAIL 지원 플랫폼인데 잠금 소스가 선택되지 않음\n'; fails=$((fails + 1)); fi
    if [ -n "$(boot_source)" ]; then printf 'ok   부팅 시각 소스 선택 -> %s\n' "$(boot_source)"
    else printf 'FAIL 지원 플랫폼인데 부팅 시각 소스가 선택되지 않음\n'; fails=$((fails + 1)); fi
  else
    if [ -z "$(lock_tool)" ] && [ -z "$(boot_source)" ]; then
      printf 'ok   비지원 플랫폼: 소스 미선택 (진입에서 거부됨)\n'
    else
      printf 'FAIL 비지원 플랫폼인데 소스가 선택됨 — 조용한 열화 경로\n'; fails=$((fails + 1))
    fi
  fi
  printf 'ok   cutpoint index 머지 -> %s\n' "$(cutpoint_index 머지)"

  # --- B: darwin-only claims ----------------------------------------------
  # BOTH conditions, and the conjunction is the point: class B validates the
  # source the seam SELECTED, so under a non-darwin injection there is no
  # selected source to validate and running these would check something the
  # driver would never reach.
  if [ "$native" = "Darwin" ] && platform_supported; then
    local tool b w
    tool=$(lock_tool)
    if [ -n "$tool" ] && [ -x "$tool" ]; then printf 'ok   잠금 바이너리 실재 -> %s\n' "$tool"
    else printf 'FAIL 선택된 잠금 바이너리 부재 (검출 잠금이 성립하지 않음)\n'; fails=$((fails + 1)); fi
    # The denylist row for this binary exists because a detach path built on it
    # does not run on the target platform. Probing for its ABSENCE is the one
    # legitimate mention, so both arms carry the same-line escape rather than
    # weakening the row.
    if command -v setsid >/dev/null 2>&1; then printf 'note setsid present (unused; nohup + set -m is the contract)\n'  # lint-bash-portability: disable=setsid
    else printf 'ok   setsid absent as expected on darwin\n'; fi  # lint-bash-portability: disable=setsid
    b=$(boot_epoch); w=$(wake_epoch)
    if [ -n "$b" ]; then printf 'ok   부팅 시각 판독 -> %s\n' "$b"; else printf 'FAIL 부팅 시각 판독 실패\n'; fails=$((fails + 1)); fi
    printf 'ok   wake 시각 판독 -> %s\n' "${w:-unset}"
  else
    printf 'note darwin 전용 확인(잠금 경합·프로세스 그룹 회수·부팅 시계)은 macOS 레그 담당\n'
  fi

  # --- C: declared but not wired ------------------------------------------
  # This driver has produced the same defect over and over: a thing is declared,
  # recorded, even computed — and nothing reads it. A constant with no reader, a
  # digest with no comparator, a function with no call site. Each looked like a
  # working mechanism in review and each did nothing at runtime, and the ones
  # that mattered were invisible precisely because they looked wired.
  #
  # It lives here rather than in a lint script of its own on purpose: a new
  # script would have to be registered in the Makefile to ever run, and an
  # unregistered lint IS this defect wearing the detector's clothes. The test
  # harness already runs `--self-check` under a sanitized interpreter, so this
  # costs zero new wiring.
  #
  # Conditionally-wired items are exempt by EXPLICIT registration, never by the
  # checker's silence, and the fact that the exemption list is non-empty is
  # itself recorded — an exemption nobody can see is indistinguishable from a
  # check that does not run.
  local unwired=0 self_file exempt name body sib
  self_file="${BASH_SOURCE[0]}"
  # Registered exemptions. Empty is the goal state; a non-empty list is reported.
  # `apply_check_entry_check` is called by the kickoff's freeze check alone, a
  # command the kickoff reference runs on the draft after sourcing this file;
  # no run path may call it, since at night the pre-apply check compares the
  # entry script in the merge tree instead.
  exempt="apply_check_entry_check"
  # The scan covers this file AND the siblings that SOURCE it. Once the policy
  # gate moved into its own file, a function's only call site could legitimately
  # live there — and a checker that reads one file would report it as dead and
  # invite its deletion. Widening the scan is more honest than an exemption
  # list: those functions are wired, just not from here. A sibling is found by
  # the line that sources this file, not by name, so the kickoff helpers that
  # source it too — the only callers of the probe-code re-ask predicate — are
  # read without this file naming them. Test scripts are left out: a call from
  # a test does not wire a function.
  body=$(sed 's/#.*//' "$self_file")
  for sib in "$(dirname "$self_file")"/*.sh; do
    [ -f "$sib" ] && [ "$sib" != "$self_file" ] || continue
    case "$(basename "$sib")" in test-*) continue ;; esac
    grep -qE '^[^#]*\. "\$[A-Z_]+/run\.sh"' "$sib" || continue
    body="$body
$(sed 's/#.*//' "$sib")"
  done

  for name in $(grep -oE '^readonly [A-Z_][A-Z0-9_]*' "$self_file" | awk '{print $2}'); do
    case " $exempt " in *" $name "*) continue ;; esac
    if [ "$(printf '%s\n' "$body" | grep -vE '^readonly '"$name"'=' | grep -cE '(^|[^A-Za-z0-9_])'"$name"'([^A-Za-z0-9_]|$)')" -lt 1 ]; then
      printf 'FAIL 선언됐으나 독자 없음 (상수): %s\n' "$name"; unwired=$((unwired + 1))
    fi
  done

  for name in $(grep -oE '^[a-z_][a-z0-9_]*\(\)' "$self_file" | tr -d '()'); do
    case " $exempt " in *" $name "*) continue ;; esac
    # Call sites are occurrences outside the definition line. `main` never has
    # one by construction, so the file's own entry point is the one shape this
    # cannot judge and it is registered rather than special-cased silently.
    if [ "$(printf '%s\n' "$body" | grep -cE '(^|[^A-Za-z0-9_])'"$name"'([^A-Za-z0-9_(]|$)')" -lt 1 ]; then
      printf 'FAIL 정의됐으나 호출부 0 (함수): %s\n' "$name"; unwired=$((unwired + 1))
    fi
  done

  # A digest that is computed and never compared is the same defect in its most
  # expensive form: it reports a measurement nobody acts on.
  for name in $(grep -oE '^[a-z_][a-z0-9_]*_digest\(\)' "$self_file" | tr -d '()'); do
    case " $exempt " in *" $name "*) continue ;; esac
    if [ "$(printf '%s\n' "$body" | grep -cE '(=|\[ )"?\$\('"$name"'|'"$name"'.*(!=|=)')" -lt 1 ]; then
      printf 'FAIL 계산되나 비교자 없음 (다이제스트): %s\n' "$name"; unwired=$((unwired + 1))
    fi
  done

  if [ -n "$exempt" ]; then
    printf 'note 조건부 배선 예외 등재:%s\n' "$exempt"
  else
    printf 'ok   조건부 배선 예외 없음 (등재 목록 비어 있음)\n'
  fi
  if [ "$unwired" = "0" ]; then printf 'ok   선언된 것에 전부 독자·호출부·비교자가 있다\n'
  else fails=$((fails + unwired)); fi

  # --- D: the orchestrator's own sources are a REGISTERED exception ---------
  # These scripts are in neither protection: not an input to the enforcement
  # surface digest, and not on the hook's deny list. That is a decision, and it
  # is asserted here so the next reader can tell it from an oversight — reading
  # the two mechanisms and finding the orchestrator absent from both looks
  # exactly like a hole, and someone closing that "hole" would break both.
  #
  # WHY EACH ONE LEAVES THEM OUT. The digest covers surfaces that neither move
  # on their own nor are shared with the installation; these files are the
  # shared installation, and every deploy would read as tampering. The hook
  # denies the rule catalog and its own directory, and widening it to the whole
  # orchestrator directory would deny the very edits a slice against this
  # repository exists to make.
  #
  # WHAT ACTUALLY PROTECTS THEM IS THE CUTPOINT, NOT A DIGEST. A segment's edits
  # land in its own linked worktree, which no running run reads; what moves the
  # tree every run loads is a MERGE, and that is what the permission cutpoint
  # governs. So the assertions below are that the two mechanisms still have the
  # shape this exception was registered against, not that the files are covered.
  local orch_ex=0 gate_file hook_file es_file n_all
  gate_file="$ORCH_DIR/gate.sh"
  hook_file="$(dirname "$ORCH_DIR")/hooks/gate-pretool.sh"
  es_file="$(dirname "$ORCH_DIR")/hooks/enforcement-surfaces.sh"
  if [ -f "$gate_file" ]; then
    n_all=$(sed -n '/^gate_surface_digest_raw()/,/^}/p' "$gate_file" | sed 's/#.*//' \
            | grep -cE 'ORCH_DIR|orchestrator' || true)
    if [ "${n_all:-0}" = "0" ]; then
      printf 'ok   등재된 예외: 구속면 다이제스트의 입력에 오케스트레이터 소스가 없다\n'
    else
      printf 'FAIL 구속면 다이제스트가 오케스트레이터 소스를 입력으로 삼는다 (%s건) — 등재된 예외와 어긋난다\n' "$n_all"
      orch_ex=$((orch_ex + 1))
    fi
  else
    printf 'FAIL 게이트 파일이 없어 등재된 예외를 확인할 수 없다: %s\n' "$gate_file"
    orch_ex=$((orch_ex + 1))
  fi
  self_check_surface_mentions "$hook_file" "$es_file" || orch_ex=$((orch_ex + $?))
  fails=$((fails + orch_ex))

  if [ "$fails" = "0" ]; then printf 'self-check: PASS\n'; return 0; fi
  printf 'self-check: %s FAIL\n' "$fails"; return 1
}

self_check_surface_mentions() {
  # self_check_surface_mentions <hook file> <classifier file> — the self-check's
  # assertions on where the orchestrator is mentioned in the hook and the
  # enforcement-surface classifier. Prints one `ok`/`FAIL` line per assertion
  # and returns the number of FAIL lines. A function of its own so a test can
  # point it at a mutated pair without running the whole self-check once per
  # mutation.
  local hook_file="$1" es_file="$2" orch_ex=0 n_all n_rules n_rec
  if [ -f "$hook_file" ] && [ -f "$es_file" ]; then
    # Every mention of the orchestrator in the hook's deny list must BE the
    # rule-catalog arm. A count comparison rather than a pattern match: it fails
    # the moment an arm is widened, which a "does the rules arm exist" check
    # would not.
    #
    # THE ARMS LIVE IN THE CLASSIFIER NOW, NOT IN THE HOOK. The hook sources
    # `enforcement-surfaces.sh` and picks only a message per class token, so the
    # count moved with the globs: the hook itself must mention the orchestrator
    # nowhere, and in the classifier every mention must be the rule-catalog
    # glob, at least once. Checking only the hook would pass vacuously on the
    # day the glob moved out of it, and a widening written into the classifier
    # is exactly what this assertion exists to catch.
    #
    # OCCURRENCES, NOT LINES. `grep -c` counts matching LINES, and the widening
    # this assertion exists to catch does not need a new line: an arm widened in
    # place to `*/orchestrator/rules/*|*/orchestrator/*)` leaves both counts at 1
    # and passes, while denying every edit under the orchestrator directory —
    # the exact shape the registered exception says is NOT denied. `grep -o`
    # emits one line per occurrence, so the union spelling reads 2 against 1.
    #
    # `orchestrator-dir` IS SUBTRACTED, AND THE SUBTRACTION IS REGISTERED HERE
    # RATHER THAN LEFT TO THE CHECKER'S SILENCE. That name is a RUN DIRECTORY
    # RECORD FILE — `$RUN_DIR/orchestrator-dir`, one of the values the gate
    # re-reads as its own baseline — and the hook anchors it for the same reason
    # it anchors `config-dir`. It is not a path under the orchestrator source
    # directory, which is what the registered exception is about, so counting it
    # here would turn a widening detector into noise and force the anchor to be
    # dropped for a reason that has nothing to do with the boundary.
    #
    # THE DETECTOR IS NOT WEAKENED BY THIS. Every spelling that would deny edits
    # under the orchestrator directory — `*/orchestrator/*`, `*/orchestrator)`,
    # `"$ORCH_DIR"/*` written literally — still lands in `n_all` and not in
    # `n_rules`, because none of them is the string `orchestrator-dir`.
    n_all=$(sed 's/#.*//' "$hook_file" | grep -o 'orchestrator' | grep -c . || true)
    n_rec=$(sed 's/#.*//' "$hook_file" | grep -o 'orchestrator-dir' | grep -c . || true)
    n_all=$(( ${n_all:-0} - ${n_rec:-0} ))
    if [ "${n_all:-0}" = "0" ]; then
      printf 'ok   훅 자신에는 오케스트레이터 언급이 없다 (거부 팔은 분류기에 있다)\n'
    else
      printf 'FAIL 훅의 orchestrator 언급 %s건 — 거부 팔은 분류기에만 있어야 하므로 등재된 예외의 문면과 어긋난다\n' \
        "${n_all:-0}"
      orch_ex=$((orch_ex + 1))
    fi
    n_all=$(sed 's/#.*//' "$es_file" | grep -o 'orchestrator' | grep -c . || true)
    n_rules=$(sed 's/#.*//' "$es_file" | grep -o '\*/orchestrator/rules/\*' | grep -c . || true)
    if [ "${n_rules:-0}" -ge 1 ] && [ "${n_all:-0}" = "${n_rules:-0}" ]; then
      printf 'ok   등재된 예외: 훅 거부 목록에 오케스트레이터 소스가 없다 (거부되는 것은 룰 카탈로그뿐)\n'
    else
      printf 'FAIL 분류기의 orchestrator 언급 %s건 중 룰 카탈로그 분기는 %s건 — 등재된 예외의 문면과 어긋난다\n' \
        "${n_all:-0}" "${n_rules:-0}"
      orch_ex=$((orch_ex + 1))
    fi
  else
    printf 'FAIL 훅 파일이나 분류기 파일이 없어 등재된 예외를 확인할 수 없다: %s %s\n' "$hook_file" "$es_file"
    orch_ex=$((orch_ex + 1))
  fi
  return "$orch_ex"
}

# ---------------------------------------------------------------------------
# Escalation ladder. Problem identity is (normalized path, category tag) and is
# deliberately SEVERITY-FREE: severity is not a property of the defect but a
# measurement re-derived every cycle, so putting it in the key splits one defect
# into two whenever the reading changes, each granted a fresh budget at rung 1.
# Neither would ever accumulate enough recurrences to reach the human rung, and
# the ladder — the only structural bound on re-fix depth — disarms itself.
# ---------------------------------------------------------------------------
LADDER=""

# The manifest declares how many rungs this run may climb (4 or 2). It is NOT a
# clamp. A clamp would silently rewrite a rung-4 transition into a rung-2 one, so
# the shipped `case "$rung" in 4) park` arm becomes unreachable and the TERMINAL
# rung disarms itself — the ladder would then have no end at all. What the
# declaration does instead is make a transition into a rung outside the available
# set park immediately, with its own reason.
ladder_available() {
  local n
  [ -n "$MANIFEST" ] && n=$(manifest_field '인가' '사다리 가용 단 수')
  case "${n:-}" in
    2) printf '2' ;;
    4|'') printf '%s' "$LADDER_RUNGS" ;;
    *) printf '%s' "$LADDER_RUNGS" ;;
  esac
}

# Problem identity carries the REPOSITORY. Without it two repositories that share
# a path — and they do, `plugins/cc-cmds/...` is the same string in every clone —
# collapse into one identity, so a defect in one spends the other's rungs and the
# ladder reaches its terminal rung for a file nobody touched twice.
identity_of() {
  local seg="$1" path="$2" cat="$3" slug
  slug=$(seg_slug "$seg" 2>/dev/null); [ -n "$slug" ] || slug='(레포 미상)'
  printf '%s::%s::%s' "$slug" "$path" "$cat"
}

ladder_init() { LADDER="$RUN_DIR/ladder.tsv"; : > "$LADDER"; }

# The rung this identity has already consumed, or 0.
#
# There used to be a file-level inheritance arm here — a new identity in a file
# that had already consumed the root-redesign rung would inherit it. It was
# measured against the arrival order that actually occurs and fired ZERO times:
# the identities of one file are all introduced while that file's maximum is
# still 1, so the threshold it guarded is never reached. Worse than useless, it
# told a reader the cycle bound came from a per-file collapse when the bound
# comes from each identity climbing its own rungs. The cap is unchanged by its
# removal, because the cap never depended on it.
ladder_rung() {
  local path="$1" cat="$2" exact
  exact=$(awk -F'\t' -v p="$path" -v c="$cat" '$1==p && $2==c {print $3}' "$LADDER" | tail -1)
  [ -n "$exact" ] && { printf '%s' "$exact"; return 0; }
  printf '0'
}

# Returns the next rung, or 99 when that rung is not in the available set. The
# caller parks on 99 with its own reason — clamping here is the failure mode
# described above.
ladder_bump() {
  local path="$1" cat="$2" cur next avail
  cur=$(ladder_rung "$path" "$cat")
  next=$((cur + 1))
  avail=$(ladder_available)
  [ "$next" -gt "$LADDER_RUNGS" ] && next="$LADDER_RUNGS"
  if [ "$next" -gt "$avail" ]; then printf '99'; return 0; fi
  printf '%s\t%s\t%s\n' "$path" "$cat" "$next" >> "$LADDER"
  printf '%s' "$next"
}

# ---------------------------------------------------------------------------
# Base drift and merge ordering
# ---------------------------------------------------------------------------
BASE_BRANCH=""

# Whether a target has a remote named `origin`, read from the disk. This is the one
# judgement every base-ref consumer below shares: a target with no `origin` has no
# remote-tracking refs at all, so its base is its local branch head. A root that
# does not resolve reads as having a remote, because every consumer's behaviour
# before this function existed assumed a remote-tracking ref and an unknown target
# keeps that behaviour.
#
# THE JUDGEMENT IS FROZEN PER RUN, as `base_branch` is. The first answer for a
# target is written to `$RUN_DIR/target-origin.<alias>` as `<root>\t있음|없음`,
# and every later call of the run whose root is the same reads it back. Adding,
# renaming or removing `origin` is a worktree write a stage may make, and a
# judgement read afresh on every act would let that one write switch the gate's
# base-move check off, or move the review line's base onto a local branch the
# same stage can move. A cached answer for another root is measured again, so a
# run whose alias resolves somewhere else is not handed the old repository's
# answer. With no run directory (before kickoff, `--preflight`) nothing is
# written; a root that does not resolve reads as having a remote and is not
# written either. The write is a temporary file in the same directory renamed
# over the answer, so a reader never sees half a line.
target_has_origin() {
  local al="${1:-$(home_alias)}" root f v tmp
  alias_root_into root "$al" 2>/dev/null || return 0
  [ -n "$root" ] || return 0
  f="${RUN_DIR:-}/target-origin.$al"
  if [ -n "${RUN_DIR:-}" ] && [ -f "$f" ]; then
    # The whole file, read with the builtin; `read` reports end of file with
    # rc 1 after it has filled `v`.
    v=''
    { IFS= read -r -d '' v; } 2>/dev/null < "$f" || :
    if [ "${v%%$'\t'*}" = "$root" ]; then
      case "${v#*$'\t'}" in
        있음) return 0 ;;
        없음) return 1 ;;
      esac
    fi
  fi
  if ( cd "$root" && git remote get-url origin >/dev/null 2>&1 ); then v=있음; else v=없음; fi
  if [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR" ]; then
    tmp=$(mktemp "$RUN_DIR/.target-origin.$al.XXXXXX" 2>/dev/null) || tmp=''
    if [ -n "$tmp" ]; then
      if printf '%s\t%s' "$root" "$v" > "$tmp" 2>/dev/null; then
        mv -f "$tmp" "$f" 2>/dev/null || rm -f "$tmp"
      else
        rm -f "$tmp"
      fi
    fi
  fi
  [ "$v" = 있음 ]
}

# The full ref name of a target's base: `refs/remotes/origin/<base>` when the
# target has `origin`, `refs/heads/<base>` when it does not. A target with no
# remote is merged by nobody but the person who owns it, so its local branch is
# the truth of its base. Fails when `base_branch` fails.
base_ref() {
  local al="${1:-$(home_alias)}" b
  b=$(base_branch "$al") || return 1
  [ -n "$b" ] || return 1
  if target_has_origin "$al"; then
    printf 'refs/remotes/origin/%s' "$b"
  else
    printf 'refs/heads/%s' "$b"
  fi
}

# Per-alias, and cached per alias on disk rather than in one global — a shell
# without associative arrays is the floor here, and a single global would hand
# the second repository the first one's base branch.
base_branch() {
  local al="${1:-$(home_alias)}" root f b
  if [ -n "$MANIFEST" ] && [ "$al" != "." ]; then
    target_field_into b "$al" '베이스 브랜치'
    # `(없음)` is the explicit absence marker, not a branch name. Returned
    # verbatim it reached `base_sha` as `refs/remotes/origin/(없음)`, so the one
    # spelling the preflight exempted was exactly the one no consumer could
    # handle. Falling through derives a name instead, which is what the marker
    # asks for.
    case "$b" in ''|'(없음)') : ;; *) printf '%s' "$b"; return 0 ;; esac
  fi
  f="${RUN_DIR:-}/base-branch.$al"
  [ -n "${RUN_DIR:-}" ] && [ -f "$f" ] && { cat "$f"; return 0; }
  [ -n "$BASE_BRANCH" ] && [ -z "${RUN_DIR:-}" ] && { printf '%s' "$BASE_BRANCH"; return 0; }
  root=$(alias_root "$al") || return 1
  b=$( cd "$root" && { git rev-parse --abbrev-ref origin/HEAD 2>/dev/null | sed 's#^origin/##'; } )
  # `2>/dev/null || true` on the fallback too. In a repository with no commits
  # `rev-parse --abbrev-ref HEAD` exits 128, and as the last command of an `A || B`
  # list that status is `set -e`'s to act on — the subshell died, the caller took
  # an empty value and the reason was nowhere. This arm only became reachable when
  # `(없음)` started falling through to derivation.
  [ -n "$b" ] || b=$( cd "$root" && { git rev-parse --abbrev-ref HEAD 2>/dev/null || true; } )
  # A DERIVED NAME IS VERIFIED BEFORE IT IS FROZEN. `origin/HEAD` is a symbolic ref
  # that `git clone` writes and `git init` + `git remote add` does not, so the
  # second arm answers with whatever branch is checked out in the main worktree —
  # a person's `hotfix/x` became the run's base, silently, and the frozen value
  # then reached the worktree branch point, the ledger, the drift comparison and
  # the rebase target. Before the sentinel fell through here the same input failed
  # loudly at `base_sha`; refusing here keeps that loudness and moves it earlier.
  # A target with no `origin` is verified against the local branch ref, which is
  # the ref `base_ref` hands its consumers.
  if target_has_origin "$al"; then
    { [ -n "$b" ] && ( cd "$root" && git rev-parse --verify --quiet "refs/remotes/origin/$b" >/dev/null 2>&1 ); } || {
      warn "대상 '$al' 의 베이스 브랜치를 유도했으나 원격 추적 ref 로 해소되지 않습니다: ${b:-(유도 실패)}"
      return 1
    }
  else
    { [ -n "$b" ] && ( cd "$root" && git rev-parse --verify --quiet "refs/heads/$b" >/dev/null 2>&1 ); } || {
      warn "대상 '$al' 의 베이스 브랜치를 유도했으나 로컬 브랜치 ref 로 해소되지 않습니다: ${b:-(유도 실패)}"
      return 1
    }
  fi
  BASE_BRANCH="$b"
  [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR" ] && printf '%s' "$b" > "$f"
  printf '%s' "$b"
}

# Refresh the remote-tracking refs. This does NOT touch the working tree — it
# reads the remote and moves `refs/remotes/origin/*` only — so it is compatible
# with the decision never to fast-forward the tree a human is working in.
# That decision has exactly one exception: right before a new run is pinned,
# `pin_sync` in pin.sh fast-forwards the plugin's source checkout, `--ff-only`
# and only when no local change is in the way.
# The root is resolved into a variable rather than substituted into `cd`: an alias
# the manifest does not declare makes `alias_root` fail and print nothing, and
# `cd ""` is a successful no-op — so the fetch would have run in whatever directory
# the driver happened to be in. Kickoff calls this for every declared target, which
# is where an unresolvable one is most likely to appear.
#
# THE OUTCOME IS RECORDED EVEN THOUGH IT IS NOT RETURNED. Staying quiet is right
# for the consumption sites — a stale remote-tracking set is worse than no
# refresh but neither is worth stopping a run for — and `|| true` with
# `2>/dev/null` makes offline, an expired credential, a remote not named `origin`
# and an unresolvable alias one indistinguishable silence. Kickoff is the ONE
# caller that turns that silence into a hard stop, and its message asserted "even
# after the fetch", which sends the person reading it at 3am to the branch name
# when the real cause was the network. The status goes in a variable so that one
# caller can say which of the two it is; every other caller is unchanged.
BASE_FETCH_RC=0

base_fetch() {
  local al="${1:-$(home_alias)}" root
  BASE_FETCH_RC=0
  root=$(alias_root "$al") || { BASE_FETCH_RC=2; return 0; }
  [ -n "$root" ] || { BASE_FETCH_RC=2; return 0; }
  # A target with no `origin` has nothing to fetch; status 3 says so.
  target_has_origin "$al" || { BASE_FETCH_RC=3; return 0; }
  ( cd "$root" && git fetch --quiet origin 2>/dev/null ) || BASE_FETCH_RC=1
  return 0
}

base_fetch_note() {
  # The clause kickoff's hard stop puts in front of "no such remote-tracking ref",
  # so the sentence states what was observed rather than what was assumed.
  case "${BASE_FETCH_RC:-0}" in
    1) printf 'fetch 가 실패했습니다 — 오프라인·자격 만료·원격 이름이 origin 이 아님 중 하나일 수 있습니다' ;;
    2) printf '대상 루트를 해소하지 못해 fetch 를 시도하지도 못했습니다' ;;
    3) printf '원격이 없어 fetch 하지 않았습니다' ;;
    *) printf 'fetch 는 성공했습니다' ;;
  esac
}

# The status-preserving sibling of `base_fetch`, and a sibling rather than a
# change to it: `base_fetch`'s callers want a best-effort refresh and its `|| true`
# with `2>/dev/null` is the right contract there. It is the wrong contract for a
# caller that has to tell a refreshed tracking ref from a stale one — a failed
# fetch leaves the old ref in place, and an ancestor test run against it answers
# confidently and answers wrongly.
#
# THE REFSPEC IS EXPLICIT. Fetching the whole repository moves tracking refs that
# other decisions read, and moving them as a side effect of one landing test is a
# change nobody asked for. `GIT_TERMINAL_PROMPT=0` keeps a credential prompt from
# turning an unattended night into a wait nobody is there to answer; git's own
# slow-connection abort is the only other bound, because `timeout(1)` is not on
# stock macOS and an obligation cannot rest on a binary that may not be there.
base_fetch_ref() {
  local al="$1" br="$2" root
  root=$(alias_root "$al") || return 1
  ( cd "$root" && GIT_TERMINAL_PROMPT=0 git fetch --quiet --no-tags origin \
      "+refs/heads/${br}:refs/remotes/origin/${br}" )
}

# Resolve from the REMOTE-TRACKING ref, not the stripped local name.
#
# This is the sequential-base premise, and without it the premise is false. The
# merges happen on the server (`gh pr merge`), so a local branch ref never
# advances; segment k+1 would then branch from a base that does not contain k's
# merge and the overlapping declared files become CONCURRENT edits — exactly the
# case the design excludes by assuming sequentiality. Two more things break from
# the same root: external-drift detection compares against this value and would
# never fire, and the apply worktree pins a merge commit that exists only on the
# remote. A target with no `origin` has no server merging into it, so `base_ref`
# hands it the local branch ref instead.
base_sha() {
  local al="${1:-$(home_alias)}"
  ( cd "$(alias_root "$al")" && git rev-parse "$(base_ref "$al")" )
}

# Rebase onto the segment's own base after external drift. There is exactly one
# kind of conflict left to handle: SOMEONE ELSE moved the base. The sibling arm
# that used to sit here answered a conflict between two segments of one parallel
# wave, and there are no parallel waves — `segment_cycle` has one call site and no
# `&`, so that arm was unreachable and the flag it set could never be read true.
rebase_onto_base() {
  local seg="$1" wt="$2" al="${3:-}"
  ( cd "$wt" && git rebase "$(base_branch "${al:-$(seg_alias "$seg")}")" >/dev/null 2>&1 ) && return 0
  ( cd "$wt" && git rebase --abort >/dev/null 2>&1 || true )
  # Never auto-resolve and never wake anyone: route this one segment up the
  # ladder and let the rest of the run keep going.
  warn "$seg: 외부 드리프트와 충돌 — 이 세그먼트만 사다리로"
  return 1
}

# ---------------------------------------------------------------------------
# Review crash recovery — dispatched BEFORE the park, and only for a crash.
#
# The other terminal classes are precondition stops, and crash durability and
# precondition stops are disjoint failure classes: proposing a partial result to
# a stage that never started is a category error. Those classes take today's
# park unchanged.
#
# Three duties, and the driver is the only party that can discharge any of them.
#
#   (a) THE REPORT PATH TRAVELS ON THE DISPATCH LINE. It is the premise of the
#       recovery arm's absence-conditional CAS, and the only way a recovery
#       report lands on the path the driver actually reads. A recovery written
#       anywhere else is invisible to the terminal predicate however correct it
#       is, so a fully witness-resolved recovery would still read as "no
#       artifact" and park the segment.
#   (b) THE SCRATCH DIRECTORY IS NAMED, or nothing is dispatched. The driver is
#       the only party that knows which attempt it observed — each retry gets its
#       own directory and each writes `epoch 1`, so nothing inside them
#       distinguishes the attempts. With two or more candidates this names none
#       and parks with them enumerated; dispatching unnamed would buy a stage
#       that is certain to refuse.
#   (c) REACHING STEP 4 IS DECIDED BY THAT DIRECTORY'S EXISTENCE. None means the
#       stage died before its first spawn, so there is nothing on disk to
#       recover from and the park says exactly that.
#
# `predicate_review` IS NOT TOUCHED, here or anywhere else. If the recovery
# clears it the cycle continues into triage; if it does not, the segment parks
# and a person has somewhere to arrive. Wanting to edit the predicate is the
# signal that one of the two clauses above was implemented wrong.
#
# The dispatch id is `S5R:` rather than `S5:` so that `stage_attempt`'s
# `파견 id=` count, `stage_log_path`, `halt_record_path` and `kill_permitted`
# all separate the recovery from the review it recovers. Both ids fall to the
# `generic` settings variant — neither matches `stage_spawn`'s `*review*` arm —
# so the recovery runs under exactly the hook coverage the original stage ran
# under. `kill_permitted` normalizes on `${1%%:*}`, so `S5R` has to be its own
# entry in `boundary_idempotent`; without it a stalled recovery burns the whole
# backoff and lands on `human_reconcile` instead of being signalled.
review_slice_flag() {
  # review_slice_flag <segment> — ` --slice <segment>` when the document's
  # slicing is declared (the segment id is the slice id), nothing otherwise.
  # The review then keeps another slice's findings out of its counts, which
  # is what lets a slice's `발견 요약` feed this slice's `다음` alone. The
  # recovery review carries it too: it rewrites the same report.
  [ -n "${DOC:-}" ] || return 0
  [ "$(slicing_branch "$DOC")" = "선언통치" ] || return 0
  printf ' --slice %s' "$1"
}

review_transient_tally() {
  # review_transient_tally <segment> — two words: how many of this run's own
  # S5 `stage-result` rows of the segment carry `일시 원인=예` after its last
  # `cycle` row, and the `일시 원인` of the last such S5 row (`-` when it has
  # none or there is no row). File order, so "after" is where the row sits.
  # The block scoping is `run_section_rows`'s, and the field split is exact.
  RTT_SEG="$1" awk -v h="## 실행 $RUN_ID" -v scope="${LEDGER_SCOPE:-블록}" '
    function fld(row, key,   n, f, i, s, p, v) {
      v = ""; n = split(row, f, "|")
      for (i = 2; i <= n; i++) {
        s = f[i]; sub(/^ +/, "", s); sub(/[ \t]+$/, "", s); p = index(s, "=")
        if (p > 0 && substr(s, 1, p - 1) == key) v = substr(s, p + 1)
      }
      return v
    }
    BEGIN { whole = (scope == "파일"); inblk = whole; n = 0; last = "-" }
    !whole && $0 == h { inblk = 1; next }
    !whole && substr($0, 1, 3) == "## " { inblk = 0 }
    !inblk { next }
    index($0, "- `cycle`") == 1 && fld($0, "세그먼트") == ENVIRON["RTT_SEG"] { n = 0; last = "-"; next }
    index($0, "- `stage-result`") == 1 && fld($0, "세그먼트") == ENVIRON["RTT_SEG"] \
      && fld($0, "스테이지") == "S5" && fld($0, "기록자") == "드라이버" {
        last = fld($0, "일시 원인"); if (last == "") last = "-"
        if (last == "예") n++
      }
    END { printf "%d %s\n", n, last }' "$LEDGER" 2>/dev/null || printf '0 -\n'
}

review_transient_count() {
  # review_transient_count <segment> — the first word of the tally.
  review_transient_tally "$1" | cut -d' ' -f1
}

review_last_s5_transient() {
  # review_last_s5_transient <segment> — 0 when the segment's last S5 row of
  # this run, after its last `cycle` row, reads `일시 원인=예`.
  [ "$(review_transient_tally "$1" | cut -d' ' -f2)" = "예" ]
}

review_recover() {
  local seg="$1" cycle="$2" sid="$3" rp="$4" cwd="$5" branch="$6" class="$7" recheck="${8:-}"
  # A RECOVERED RE-CHECK IS STILL A RE-CHECK. `recheck` is the cap report the
  # original line carried as `--recheck`; the recovery line carries it too, so
  # the recovered report re-judges the cap report's items. Without it the
  # report counts only new findings, and an item the lead fix recorded as
  # `수정 불가` drops out of `발견 요약` — a `0/0` the `다음` table reads as
  # `머지`.
  #
  # A review the driver reaped from the limit-shape arm is in the same state a
  # crashed one is — gone mid-flight, witness directory possibly on disk — and
  # it was reaped BECAUSE `S5` is boundary idempotent, so the recovery dispatch
  # is its disposition too. It arrives under its own class rather than as a
  # crash, which is what keeps the two countable apart on the ledger.
  # A refused review never arrives here — its caller sends it to
  # `refusal_or_park` — and is parked under the refusal's own cause if it does.
  case "$(terminal_route_class "$class")" in
    '크래시'|'한도-형상 회수') : ;;
    '거절 종료') park "$seg" cone "거절 소진" "게이트 park" "리뷰 종단 부류 $class"; return 1 ;;
    *) park "$seg" cone 무효화 "게이트 park" "리뷰 종단 부류 $class"; return 1 ;;
  esac
  if predicate_review "$rp"; then
    park "$seg" cone 무효화 "게이트 park" \
      "리뷰 $class — 리포트에 종료 술어 줄이 이미 있어 복구를 파견하지 않는다"
    return 1
  fi
  local att dirs n=0
  att=$(stage_attempt_pinned "$sid")
  dirs=$(witness_dirs_for_attempt "$sid" "$att")
  # Guarded on `-n` rather than written as the `grep -c . || printf '0'` fallback
  # used elsewhere in this file. On empty input `grep -c` prints `0` AND exits 1,
  # so that fallback appends a second `0` and the value matches neither branch
  # below — the no-directory case would take the cannot-name park carrying the
  # wrong reason, and the Step-4 verdict would be unreachable.
  [ -z "$dirs" ] || n=$(printf '%s\n' "$dirs" | grep -c .)
  # A REVIEW THAT DIED OF A DROPPED CONNECTION OR A SERVER ERROR (5xx, 529)
  # BEFORE SAVING ANYTHING is sent
  # again rather than parked: a crash whose S5 row reads `일시 원인=예`, no
  # report at `rp` and no witness directory for the attempt. The bound is this
  # driver's own S5 rows with that field after the segment's last `cycle` row —
  # two re-dispatches per cycle, the third crash parks with the text below. The
  # driver has no model turn to prove the connection is back, so one probe has
  # to answer first; a probe that fails parks without spending the bound.
  if [ "$n" = "0" ] && [ "$(terminal_route_class "$class")" = "크래시" ] && [ ! -e "$rp" ] \
     && [ "$(review_transient_count "$seg")" -le 2 ] && review_last_s5_transient "$seg" \
     && net_probe_once; then
    log "$seg: 리뷰 $class — 전송 단절, 연결 확인 뒤 같은 사이클·같은 리포트 경로로 다시 파견한다 ($rp)"
    return 2
  fi
  if [ "$n" = "0" ]; then
    park "$seg" cone 무효화 "게이트 park" \
      "리뷰 $class — 시도 $att 의 위트니스 디렉터리가 없어 Step 4 미도달, 복구를 파견하지 않는다"
    return 1
  fi
  if [ "$n" != "1" ]; then
    park "$seg" cone 무효화 "게이트 park" \
      "리뷰 $class — 시도 $att 에 위트니스 디렉터리 ${n}개, 지명 불가: $(printf '%s' "$dirs" | tr '\n' ' ')"
    return 1
  fi
  local rsid="S5R:$seg:$cycle" rc pred rclass reaped acct
  log "$seg: 리뷰 $class — 복구 스테이지 파견 (scratch $dirs)"
  # Dispatching on top of a still-running original gives the report path two
  # writers, which is the risk the publication rule is built to close. What this
  # call does about that is less than it looks, and the honest statement is:
  #
  # The call below is a no-op on every path that reaches here. Of the three
  # `continue` arms in `stage_wait_all`'s limit-shape branch, two already called
  # `reap_orphan` and it removed the pid file; the third parks, and it is
  # unreachable for `S5` anyway because `kill_permitted` truncates at the first
  # colon and `boundary_idempotent` admits `S5`. `stage_collect` also removes the
  # pid file. So `reap_orphan` returns at its first line and signals nothing.
  #
  # The signal, where one was sent, therefore went at some earlier and
  # unrecorded moment — the residual is an unconfirmed signal, not a missing
  # one. The `.reaped` stamp carries no timestamp, so what it makes observable
  # is the verdict at that moment and not when it fell or how long it lasted;
  # it is read below and carried on the ledger row. The two predicate
  # checks in the publication rule narrow the remaining window; **no upper bound
  # on it is claimed here.** The call is kept because a future arm that does
  # leave a pid file must be reaped, and `boundary_idempotent` already admits
  # `S5`, so no new authorization is needed.
  reap_orphan "$sid"
  reaped=$(cat "$RUN_DIR/$sid.reaped" 2>/dev/null || printf '')
  reaped="${reaped##* }"
  [ -n "$reaped" ] || reaped=미상
  # The original review lineage's lease goes back before the recovery asks the
  # router, as an implementation fix's does: the recovery is a lineage of its
  # own, and a lease the failed review still held would count against it as
  # another lineage's live heavy grant.
  spawn_lineage_release "$sid"
  local src=0
  stage_spawn "$rsid" "$cwd" "/cc-cmds:review-unattended $branch --recover --scratch-dir $dirs --report-path $rp$(review_slice_flag "$seg")${recheck:+ --recheck $recheck}$(review_expand_flag) \"설계는 $(doc_arg)\"" || src=$?
  if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
    park_router "$seg" "$seg" cone; return 1
  fi
  [ "$src" = "0" ] || (exit "$src")
  stage_wait_all "$rsid"
  rc=$(cat "$RUN_DIR/$rsid.rc" 2>/dev/null || printf '1')
  if predicate_review "$rp"; then pred=0; else pred=1; fi
  rclass=$(classify_termination "$rsid" "$rc" "$pred")
  acct=$(stage_account_of "$rsid")
  local om ro re
  om=$(stage_org_moves_of "$rsid"); ro=$(stage_reattach_org_of "$rsid"); re=$(stage_reattach_ctx_of "$rsid")
  ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S5R" "파견 id=$rsid" "종료 코드=$rc" \
    "아티팩트 술어 결과=$pred" "실행 버전=$(stage_attempt_pinned "$rsid")" \
    "세션 id=$(stage_session_id "$rsid")" "부모=$(stage_parent_id)" \
    "압축 창=$(stage_window_of "$rsid")" "레인=$(stage_lane_of "$rsid")" ${acct:+"계정=$acct"} \
    ${om:+"조직 이동=$om"} ${ro:+"재부착 조직=$ro"} ${re:+"재기록 추정=$re"} "기록자=드라이버" \
    "effort=$(stage_effort_rec_of "$rsid")" "서빙 모델=$(stage_served_model_of "$(stage_log_path "$rsid")")" \
    "종단 부류=$rclass" "실패 서명=$(row_signature "$rsid" review "$rclass" - "$rp")" \
    "복구 scratch=$dirs" "원회수=$reaped"
  absorb_stage_judgment "$rsid" "$seg" "$(seg_alias "$seg")"
  [ "$rclass" = "정상 완료" ] || { park "$seg" cone 무효화 "게이트 park" \
      "리뷰 복구 종단 부류 $rclass — 부분 계층 복구는 종료 술어 줄을 내지 않는다"; return 1; }
  spawn_lineage_release "$rsid"
  return 0
}

# ---------------------------------------------------------------------------
# One segment's S4..S8 cycle
# ---------------------------------------------------------------------------
lead_fix_stage() {
  # lead_fix_stage <segment> <worktree> <branch> <cycle> <cap report>
  #                <declared files> <stash before> <segment repo>
  # — S5F, a lead fix after the cycle cap: a review stage run in the segment's
  # worktree that fixes the last report's P0 and P1 and writes one line per
  # item to the fix record. 0: go on to the re-check review of the same
  # iteration, whatever the fix did; 1: parked.
  #
  # NEVER DISPATCHED TWICE IN ONE ROUND. A crash, a usage limit, a reap or a
  # continuation that ran out goes on to the re-check as it stands: the
  # re-check reads the record and the tree, and an item the lead fix did not
  # reach stays a finding there. The `lead-fix` row is what keeps a resumed
  # run from dispatching it again — the gate's `다음` reads `확인 리뷰` until
  # the re-check's row stands, and only that re-check can send the segment
  # round to another lead fix.
  local seg="$1" wt="$2" branch="$3" cycle="$4" crp="$5" files="$6" stash_before="$7" seg_repo="$8"
  local sid="S5F:$seg:$cycle" src=0 rc pred class acct line unmet
  line="/cc-cmds:review-unattended $branch --lead-fix $crp \"설계는 $(doc_arg)\""
  unmet="수정 기록 $(lead_fix_record_path "$crp") 에 상한 리포트의 P0·P1 항목마다 한 줄이 없다"
  stage_spawn "$sid" "$wt" "$line" || src=$?
  if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
    park_router "$seg" "$seg" cone
    return 1
  fi
  [ "$src" = "0" ] || (exit "$src")
  stage_wait_all "$sid"
  rc=$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')
  if predicate_lead_fix "$crp"; then pred=0; else pred=1; fi
  class=$(classify_termination "$sid" "$rc" "$pred")
  acct=$(stage_account_of "$sid")
  local om ro re
  om=$(stage_org_moves_of "$sid"); ro=$(stage_reattach_org_of "$sid"); re=$(stage_reattach_ctx_of "$sid")
  ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S5F" "종류=lead-fix" "파견 id=$sid" "종료 코드=$rc" \
    "아티팩트 술어 결과=$pred" "실행 버전=$(stage_attempt_pinned "$sid")" \
    "세션 id=$(stage_session_id "$sid")" "부모=$(stage_parent_id)" \
    "압축 창=$(stage_window_of "$sid")" "레인=$(stage_lane_of "$sid")" ${acct:+"계정=$acct"} \
    ${om:+"조직 이동=$om"} ${ro:+"재부착 조직=$ro"} ${re:+"재기록 추정=$re"} "기록자=드라이버" \
    "effort=$(stage_effort_rec_of "$sid")" "서빙 모델=$(stage_served_model_of "$(stage_log_path "$sid")")" \
    "종단 부류=$class" "실패 서명=$(row_signature "$sid" lead-fix "$class" "$wt" -)"
  absorb_stage_judgment "$sid" "$sid" "$(seg_alias "$seg")"

  # The lead fix commits in the segment's worktree, so it answers to the same
  # file-set and stash checks the implementation does.
  fileset_escape "$seg" "$files" "$wt" || return 1
  stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }

  case "$(terminal_route_class "$class")" in
    '정상 완료') : ;;
    '의도된 park')
      park "$seg" cone 무효화 "게이트 park" "중단 기록" "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "$sid")" 2>/dev/null)"
      return 1 ;;
    '공허한 성공'|'거절 종료')
      CONTINUE_MISSING=""
      CONTINUE_UNCLOSED=""
      local ok=0
      if [ "$class" = "거절 종료" ]; then
        refusal_or_park "$sid" "$sid" "$seg" S5F "$wt" "$line" "$unmet" "$(seg_alias "$seg")" \
          -- predicate_lead_fix "$crp" || ok=1
      else
        continue_or_park "$sid" "$sid" "$seg" S5F "$wt" "$line" "$unmet" "$(seg_alias "$seg")" \
          -- predicate_lead_fix "$crp" || ok=1
      fi
      if [ "$ok" = "1" ]; then
        [ "$CONTINUE_CLASS" != "라우터 판정" ] || { park_router "$seg" "$seg" cone "$CONTINUE_PARK_REASON"; return 1; }
        [ "$CONTINUE_CLASS" != "의도된 park" ] || { park "$seg" cone 무효화 "게이트 park" "중단 기록" "${CONTINUE_PARK_RECALL:-(없음)}"; return 1; }
        # An unfinished record is not a park: the re-check judges what is there.
        warn "$seg: 리드 수정이 끝나지 않았다 — $CONTINUE_PARK_REASON; 다시 띄우지 않고 확인 리뷰로 간다"
      fi
      fileset_escape "$seg" "$files" "$wt" || return 1
      stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; } ;;
    '크래시'|'한도-형상 회수')
      log "$seg: 리드 수정 $class — 다시 띄우지 않고 확인 리뷰로 간다" ;;
    *) park "$seg" cone 무효화 "게이트 park" "종단 부류 $class"; return 1 ;;
  esac
  spawn_lineage_release "$sid"
  return 0
}

cycle_report_of() {
  # cycle_report_of <segment> — the absolute report path of the segment's last
  # `cycle` row, read from the ledger, so a resumed run aims the lead fix and
  # the re-check at the cap report it did not write in this process.
  run_gate_call eval "gate_report_abs \"\$(gate_row_field \"\$(gate_segment_last_cycle_row $(printf '%q' "$1"))\" '리포트 경로')\"" 2>/dev/null || true
}

review_head_of() {
  # review_head_of <segment> — the `리뷰 HEAD` of the segment's last `cycle`
  # row, read from the ledger; empty when there is none.
  run_gate_call eval "gate_row_field \"\$(gate_segment_last_cycle_row $(printf '%q' "$1"))\" '리뷰 HEAD'" 2>/dev/null || true
}

merge_head_is_reviewed() {
  # merge_head_is_reviewed <segment> <PR head> <review HEAD> — 0 when the PR
  # head is the reviewed commit, or a commit whose tree is the reviewed one's
  # in the segment's repository. Either value empty, or a commit this
  # repository does not hold, is 1: an unreadable head is not a reviewed one.
  local seg="$1" head="$2" rv="$3" root ht rt
  [ -n "$head" ] && [ -n "$rv" ] || return 1
  [ "$head" != "$rv" ] || return 0
  root=$(seg_root "$seg") || return 1
  ht=$(git -C "$root" rev-parse --verify -q "$head^{tree}" 2>/dev/null) || return 1
  rt=$(git -C "$root" rev-parse --verify -q "$rv^{tree}" 2>/dev/null) || return 1
  [ -n "$ht" ] && [ "$ht" = "$rt" ]
}

dispatch_surface_note() {
  # dispatch_surface_note <segment> — ` · 강제 표면: <경로> (<분류>), …` and
  # ` · 좌석 적용 커밋: <sha> (<경로>, …); …` for an implement dispatch line,
  # each left out when its value is `없음`. The gate's two functions compute
  # them, the same ones its snapshot prints for a routing shift to copy, so a
  # fresh session learns which declared paths only a seat apply commits and
  # which commits on its branch the gate made.
  local sp sc out=''
  sp=$(run_gate_call gate_segment_surface_paths "$1" 2>/dev/null) || sp=''
  case "$sp" in ''|'없음') : ;; *) out=" · 강제 표면: $sp" ;; esac
  sc=$(run_gate_call gate_segment_seat_commits "$1" 2>/dev/null) || sc=''
  case "$sc" in ''|'없음') : ;; *) out="$out · 좌석 적용 커밋: $sc" ;; esac
  printf '%s' "$out"
}

segment_cycle() {
  local seg="$1" files="$2"
  local branch="seg/$SLUG-$seg" wt pre_head cap cycle=0 al seg_repo prev_rp="" converged=0
  # Resolved ONCE, at the top, and threaded through everything below. Every
  # git and `gh` call in this cycle belongs to this segment's repository, not
  # to whichever one the document happened to live in.
  al=$(seg_alias "$seg") || al=""
  [ -n "$al" ] || { park "$seg" cone 무효화 "게이트 park" "선언되지 않은 레포: $(plan_repo "$seg")"; return 1; }
  seg_repo=$(alias_root "$al")
  files=$(plan_uncell "$files")
  # The implementation is dispatched REIMPL_CYCLE_CAP times below the cap;
  # after that the gate's `다음` walks the ladder one step and one re-check
  # per iteration, at most RECHECK_ROUND_CAP + 1 of them, so the loop runs
  # cap + 1 + RECHECK_ROUND_CAP iterations at most. The run-level budget sums
  # the same.
  cap=$(segment_cap)
  printf '%s\n' "$seg" >> "$RUN_DIR/started.txt"

  wt=$(wt_create "$seg" "$branch") || { park "$seg" cone 무효화 "게이트 park" "워크트리 생성 실패"; return 1; }
  pre_head=$( cd "$wt" && git rev-parse HEAD )
  # THE BRANCH POINT, DERIVED ONCE AND FIXED. This is what the review's
  # `--base-sha` carries, and it is NOT `pre_head`: this function already keeps
  # the two apart on the row below, naming one `사전 HEAD` and the other
  # `베이스 sha`. Fixing it here rather than re-deriving at dispatch answers the
  # objection that a later derivation reads whatever the base is by then.
  local seg_base; seg_base=$(base_sha "$al")
  local stash_before; stash_before=$(stash_ref "$seg_repo")
  local plan_digest; plan_digest=$(binding_digest)
  ledger_row 'segment' "id=$seg" "상태=실행중" "브랜치=$branch" "사전 HEAD=$pre_head" \
    "레포=$(alias_slug "$al")" "베이스 sha=$(base_sha "$al")" "워크트리=$wt" \
    "plan-binding-digest=$plan_digest"

  local rc pred class acct src=0 nx_head lead_iter recheck_iter reconv_iter reimpl_iter ladder cap_rp=""
  while :; do
    # THE LOOP HEAD READS `다음`, NOT A LOCAL COUNTER ALONE. Below the cap an
    # iteration is an implementation and its review. Past the cap every
    # iteration is a step of the segment's ladder, each ending on a re-check
    # review: `리드 수정` makes it the lead fix and its re-check; `확인 리뷰`,
    # a step that stands without its re-check — a resumed run — makes it the
    # re-check alone; `재수렴` makes it the design re-convergence, the
    # re-implementation and the re-check; `재구현` the re-implementation and
    # the re-check. Read from the ledger, no step is dispatched twice however
    # the run was cut, and the gate's table ends the ladder by its re-check
    # count.
    nx_head=$(review_next_of "$seg")
    lead_iter=0; recheck_iter=0; reconv_iter=0; reimpl_iter=0; ladder=0
    case "$nx_head" in
      '리드 수정') lead_iter=1; ladder=1 ;;
      '확인 리뷰') recheck_iter=1; ladder=1 ;;
      '재수렴') reconv_iter=1; ladder=1 ;;
      '재구현') reimpl_iter=1; ladder=1 ;;
    esac
    [ "$cycle" -lt "$cap" ] || [ "$ladder" = 1 ] || break
    # A resumed run counts from zero; a ladder step is numbered past the cap and
    # past every `cycle` row the segment already has, so its re-check report
    # does not land on the path of a report an earlier cycle or step wrote.
    if [ "$ladder" = 1 ]; then
      local done_cycles
      done_cycles=$(run_gate_call gate_segment_cycle_count "$seg" 2>/dev/null) || done_cycles=0
      case "$done_cycles" in ''|*[!0-9]*) done_cycles=0 ;; esac
      [ "$cycle" -ge "$cap" ] || cycle=$cap
      [ "$cycle" -ge "$done_cycles" ] || cycle=$done_cycles
    fi
    cycle=$((cycle + 1))
    # Loop head, one of the two places the deadline is read. A gate, not a kill:
    # nothing in flight is touched, the next dispatch simply does not happen.
    if past_deadline; then
      park "$seg" cone 무효화 "예산·벽시계" "벽시계 마감 경과 — 다음 사이클을 디스패치하지 않는다"
      run_deadline_end "벽시계 마감 경과 — $seg 의 다음 사이클을 디스패치하지 않는다"
      return 1
    fi
    if [ "$(run_cycles_spend 1)" -gt "$RUN_CYCLE_BUDGET" ]; then
      park "$seg" cone 무효화 "예산·벽시계" "런 사이클 예산 ${RUN_CYCLE_BUDGET} 소진"
      return 1
    fi

    # The report a ladder step answers and its re-check reads the record from
    # is the last `cycle` row's, read from the ledger so a resumed run finds it
    # too.
    cap_rp=""
    if [ "$ladder" = 1 ]; then
      cap_rp=$(cycle_report_of "$seg")
      [ -n "$cap_rp" ] || cap_rp="$prev_rp"
      [ -n "$cap_rp" ] || { park "$seg" cone 무효화 "게이트 park" "상한 리포트 경로 없음 — 마지막 cycle 행의 리포트 경로를 읽지 못했다"; return 1; }
    fi

    # --- S1R DESIGN-LEVEL RE-CONVERGENCE -----------------------------------
    # The re-check left findings whose fix moves the binding text, so the
    # document is re-converged on that report's design-level items alone. A
    # re-convergence that did not end on its literal leaves its row and nothing
    # else: the gate's table then answers `리드 수정`, and the lead fix's
    # iteration takes this one's cycle number, since no report was written on
    # it.
    local sid
    if [ "$reconv_iter" = 1 ]; then
      local decl_before rv_verdict rclass
      decl_before=$(slice_decl_digest "$DOC" "$seg")
      sid="S1R:$seg:$cycle"
      src=0
      CC_SPAWN_PARK_TARGET="$seg" stage_spawn "$sid" "$(alias_root "$(home_alias)")" \
        "/cc-cmds:design-reconverge $(doc_arg) \"설계 수준 잔여 $cap_rp\"" || src=$?
      if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
        park_router "$seg" "$seg" cone; return 1
      fi
      [ "$src" = "0" ] || (exit "$src")
      stage_wait_all "$sid"
      spawn_lineage_release "$sid"
      if ! predicate_reconverge "$sid"; then
        rclass=$(classify_termination "$sid" "$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')" 1)
        [ "$rclass" != "정상 완료" ] || rclass='공허한 성공'
        reconverge_row "$seg" "$sid" "$rclass"
        warn "$seg: 설계 수준 재수렴이 종단 술어 없이 끝났다($rclass) — 다음 반복은 리드 수정"
        cycle=$((cycle - 1))
        continue
      fi
      reconverge_row "$seg" "$sid"
      judgment_call redesign-impact "$(stage_log_path "$sid")" >/dev/null || true
      # THE SAME SEGMENT GOES ON ONLY WHILE ITS SLICE STANDS. A moved slicing
      # declaration, or a `재설계 필요` verdict while a sibling segment has not
      # ended and holds a plan the verdict voids, is the generation path
      # every other re-convergence already takes. A re-convergence that fixed a
      # design-level finding moves the binding surface by definition, so its
      # verdict is almost always `재설계 필요`; with no open sibling that move
      # is this segment's own, and only the baseline the end-of-iteration
      # comparison reads is taken again — the router's table answers `재구현`
      # on the same ledger and re-plans siblings only.
      rv_verdict=$(run_gate_call gate_reconverge_verdict "$(stage_log_path "$sid")" 2>/dev/null) || rv_verdict=""
      if [ "$(slice_decl_digest "$DOC" "$seg")" != "$decl_before" ]; then
        log "$seg: 설계 수준 재수렴이 슬라이스 선언을 옮겼다(판정=${rv_verdict:-없음}) — 재계획 필요"
        return 2
      fi
      if [ "$rv_verdict" = "재설계 필요" ] && segment_open_sibling "$seg"; then
        log "$seg: 설계 수준 재수렴이 재설계 필요로 끝났고 계획을 가진 끝나지 않은 다른 세그먼트가 있다 — 재계획 필요"
        return 2
      fi
      plan_digest=$(binding_digest)
      log "$seg: 설계 수준 재수렴 정상 완료 — 같은 세그먼트를 재구현한다"
    fi

    # --- S4 IMPLEMENT ------------------------------------------------------
    # Not on the lead fix's iteration nor on a re-check alone: past the cap the
    # implementation is dispatched again only as a re-implementation, after a
    # re-convergence or on the gate's `재구현`.
    sid="S4:$seg:$cycle"
    if [ "$lead_iter" = 0 ] && [ "$recheck_iter" = 0 ]; then
      # `declared_files` travels ON the dispatch line. The set bounds the cycle
      # budget and the escape check judges against it, so a stage that never
      # sees it is being measured against a contract it was not told.
      # Under the document lock. The implementation arm's two reserved write
      # forms touch the design document, and the lock is DETECTING rather than
      # preventing — a busy lock means the plan was wrong, so it refuses
      # instead of queueing two read-modify-writes that were each composed
      # against pre-conflict bytes.
      with_doc_lock true || {
        park "$seg" cone 무효화 "게이트 park" "설계 문서 잠금 경합 — 두 세그먼트가 같은 문서를 쓰려 한다"
        return 1
      }
      # THE DECISIONS ARE COLLECTED BEFORE A PROCESS A PLANS, by the gate's own
      # collection (`gate_decision_collect`), so this traversal parks the same
      # segments a routed dispatch is refused for and goes on with the others.
      if [ -n "${DOC:-}" ] && ! segment_process_b "$seg"; then
        local dcl dcrc dch dcr
        dcl=$(run_gate_call gate_decision_collect_holds "$DOC" 2>/dev/null) || dcl=""
        dcrc=$(printf '%s' "$dcl" | cut -f1)
        dch=$(printf '%s' "$dcl" | cut -f2)
        dcr=$(printf '%s' "$dcl" | cut -f3)
        if [ "${dcrc:-1}" != "0" ]; then
          park "$seg" act 막힘 "게이트 park" "결정 수거 실패 — 설계 문서의 구현 전 결정을 수거하지 못했다"
          return 1
        fi
        case " $dch " in
          *" $seg "*|*" 전체 "*)
            park "$seg" act 막힘 "게이트 park" "결정 수거 보류 — 기록 $dcr 에 대한 답과 재수렴을 기다린다"
            return 1 ;;
        esac
      fi
      # THIS RELAY BELONGS TO THE FIXED-GRAPH TRAVERSAL, and it is not the only
      # consumer of an answered judgment. A run driven by the router never
      # enters this loop at all; there the live consumer is the snapshot's
      # answered-judgment array. Both readings compute from the same ledger
      # facts, so they cannot disagree about which answers are outstanding —
      # but only one of them is reached on any given run.
      local aj aj_id="" aj_stage prompt jkey
      aj=$(answered_judgment_stage "$seg" S4)
      # A FIX CYCLE NAMES WHAT IT FIXES, in the router's spelling: the previous
      # cycle's report and its P0 and P1. Without it the stage re-derives its
      # work from the document alone and the findings that sent it back reach
      # it only through whatever the plan happens to re-read. Cycle 1 has no
      # report and its line is unchanged. A re-implementation names the last
      # `cycle` row's report, the one its re-check reads again.
      local fix_target=""
      [ "$cycle" -lt 2 ] || [ -z "$prev_rp" ] || fix_target=" · 수정 대상: $prev_rp 의 P0·P1"
      [ -z "$cap_rp" ] || fix_target=" · 수정 대상: $cap_rp 의 P0·P1"
      prompt="/cc-cmds:implement-unattended $(doc_arg) \"세그먼트 $seg (사이클 $cycle) · 선언 파일: $files$(dispatch_surface_note "$seg")$fix_target\""
      STAGE_RESUME=""
      # THE KEY A JUDGMENT THIS DISPATCH EMITS IS FILED UNDER. The dispatch id,
      # so the open-judgment check in `continue_or_park` sees this stage's
      # questions and no other stage's, and `answered_judgment_stage` can
      # select the answer later. A cycle that re-attaches an answer keeps the
      # key of the stage that asked: the approval id derives from the key and
      # the question text, so the re-emission the prompt asks for reaches the
      # answered approval and records it spent, where a new key would open a
      # second question instead.
      jkey="$sid"
      if [ -n "$aj" ]; then
        aj_id=${aj%% *}; aj_stage=${aj#* }
        # THE CAP IS ON THIS SIDE BECAUSE THE PROMPT ALONE CANNOT CLOSE THE
        # LOOP. An answer leaves the candidate list only when a stage
        # re-submits the judgment, and that re-submission is instructed in
        # prose. Counting here bounds it without touching
        # `answered_judgment_stage`, whose selection must stay identical to what
        # the snapshot emits; a fourth term there would split the two readings
        # apart.
        #
        # The same answer re-attached twice that ended on one signature would
        # only meet the same wall a third time, so it falls to the plain
        # dispatch before the count runs out.
        local aj_sig aj_cause
        if aj_sig=$(same_failure_rows "| 세그먼트=$seg |" "| 스테이지=S4 |"); then
          aj_cause=${aj_sig#*/}; aj_cause=${aj_cause#*/}; aj_cause=${aj_cause%%/*}
          if [ "$aj_cause" = "$aj_id" ]; then
            warn "$seg: 판단 $aj_id 재부착이 같은 실패 사유로 끝났다 ($aj_sig) — 평범한 디스패치로 떨어진다"
            aj=""
          fi
        fi
        if [ -n "$aj" ] && [ "$(redispatch_spend "$aj_id" S4)" -gt "$REDISPATCH_MAX" ]; then
          warn "$seg: 판단 $aj_id 재부착이 상한 ${REDISPATCH_MAX}회를 넘어 평범한 디스패치로 떨어졌다"
          aj=""
        fi
      fi
      # The dispatch prompt, kept before the re-attach message replaces it: a
      # migration GRANT starts a new session, which gets this one instead.
      local aj_dispatch=""
      if [ -n "$aj" ]; then
        jkey="$aj_stage"
        STAGE_RESUME=$(stage_session_id_strict "$aj_stage")
        aj_dispatch=$prompt
        prompt="판단 승인 $aj_id 에 사람의 답이 도착했다. \`$ORCH_DIR/gate.sh answers --manifest \"\$CC_PIPELINE_MANIFEST\" --approval $aj_id\` 로 무삭제 전문을 읽고, 그 답에 따라 남은 일을 이어서 하라. 그리고 끝내기 전에 반드시 같은 판단을 다시 방출하라 — 같은 \`판단 기준\`·\`판단 근거\`로 재제출해야 게이트가 닫힌 승인의 상태를 읽어 \`해소 승인=$aj_id\` 를 담은 \`자율 승인\` 행을 남긴다. 그 행이 없으면 이 답은 소비되지 않은 것으로 남아 다음 사이클에 같은 스테이지가 같은 답을 다시 받는다. 선언 파일: $files"
        log "$seg: 답이 온 판단 $aj_id — 방출한 스테이지 $aj_stage 를 재부착한다"
      else
        aj_id=""
      fi
      # PROCESS B IS READ BEFORE THE DISPATCH, from the rows already standing:
      # the rows this attempt leaves are not evidence about which process it
      # was.
      local procb=0 att_base
      segment_process_b "$seg" && procb=1
      # Read here too, for the same reason: the base this attempt and every
      # retry or continuation of it is judged against (`s4_attempt_base`).
      att_base=$(s4_attempt_base "$wt" "$pre_head" "$procb")
      # THE ROUTER'S EVENT IS NAMED HERE, at the call: a re-attached answer is
      # a resume, everything else on this line is a first dispatch.
      local spawn_event=first
      src=0
      [ -z "$STAGE_RESUME" ] || spawn_event=resume
      STAGE_RESUME_DISPATCH=$aj_dispatch CC_SPAWN_EVENT=$spawn_event stage_spawn "$sid" "$wt" "$prompt" || src=$?
      STAGE_RESUME=""
      if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
        park_router "$seg" "$seg" cone
        return 1
      fi
      [ "$src" = "0" ] || (exit "$src")
      stage_wait_all "$sid"
      local missing="" unmet="세그먼트 브랜치에 새 커밋도 정지 기록도 없다" sclue=""
      rc=$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')
      if predicate_implement "$branch" "$att_base" "$seg"; then pred=0; else pred=1; fi
      class=$(classify_termination "$sid" "$rc" "$pred")
      # A PROCESS B THAT LEFT ITS OWN RESIDUAL ITEMS WITHOUT A RESULT LINE did
      # not finish, however clean its exit: the item is read nowhere else
      # before the merge, and after it the segment cannot be sent back. The
      # gate files the same attempt the same way; the existing continuation
      # carries it on.
      if [ "$class" = "정상 완료" ] && [ "$procb" = "1" ]; then
        missing=$(residual_share_missing "$DOC" "$seg" "$RUN_DIR/halt" "$RUN_DIR/$seg.plan.md")
        if [ -n "$missing" ]; then
          class='공허한 성공'
          unmet=$(residual_unmet_message "$missing")
        fi
      fi
      # A PROCESS A THAT MET OPEN DECISIONS OF ITS SEGMENT is admitted no plan,
      # whatever it emitted (`unresolved_closure_verdict`): the digest is
      # dropped below and a clean end is filed hollow.
      local uverdict="" uclue=""
      if uverdict=$(unresolved_closure_verdict "$class" "$procb" "$DOC" "$seg"); then
        class=${uverdict%%$'\n'*}; uclue=${uverdict#*$'\n'}
        [ "$class" != "공허한 성공" ] \
          || unmet=$(unclosed_unmet_message "$(unresolved_closure_pending "$DOC" "$seg")")
      else
        uverdict=""
      fi
      # The signature's cause: the unmet residual headings of a hollow end, the
      # first open decision of a suppressed one, the answer this attempt was
      # re-attached with, or the halt record's id.
      if [ "$class" = "공허한 성공" ]; then sclue="${uclue:-$missing}"; else sclue="$aj_id"; fi
      acct=$(stage_account_of "$sid")
      local psha; psha=$(stage_plan_sha256 "$(stage_log_path "$sid")" "$seg")
      if [ -n "$uverdict" ]; then psha=""; unresolved_plan_suppress "$RUN_DIR" "$seg"; fi
      local om ro re
      om=$(stage_org_moves_of "$sid"); ro=$(stage_reattach_org_of "$sid"); re=$(stage_reattach_ctx_of "$sid")
      # `파견 id=` carries the FULL dispatch id beside the kind. `스테이지=`
      # stays the kind because the gate's readers group on it; the attempt
      # counter needs the id it actually dispatched, and nothing else in the
      # row carries it.
      local dsf; dsf=$(doc_size_field "$sid")
      ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S4" "파견 id=$sid" "종료 코드=$rc" \
        ${dsf:+"$dsf"} "아티팩트 술어 결과=$pred" "실행 버전=$(stage_attempt_pinned "$sid")" \
        "세션 id=$(stage_session_id "$sid")" "부모=$(stage_parent_id)" \
        "압축 창=$(stage_window_of "$sid")" "레인=$(stage_lane_of "$sid")" ${acct:+"계정=$acct"} \
        ${om:+"조직 이동=$om"} ${ro:+"재부착 조직=$ro"} ${re:+"재기록 추정=$re"} "기록자=드라이버" \
        "effort=$(stage_effort_rec_of "$sid")" "서빙 모델=$(stage_served_model_of "$(stage_log_path "$sid")")" \
        ${psha:+"plan_sha256=$psha"} "종단 부류=$class" \
        "실패 서명=$(row_signature "$sid" implement "$class" "$wt" - "$sclue")"
      absorb_stage_judgment "$sid" "$jkey" "$(seg_alias "$seg")"

      fileset_escape "$seg" "$files" "$wt" || return 1
      stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }

      local retry_prompt="/cc-cmds:implement-unattended $(doc_arg) \"세그먼트 $seg (사이클 $cycle 재시도) · 선언 파일: $files$(dispatch_surface_note "$seg")$fix_target\""
      case "$(terminal_route_class "$class")" in
        '정상 완료') : ;;
        '의도된 park')
          # A refutation stop is routed by the gate's decision on its record
          # (`s4_refutation_turn`, then `s4_park_unfinished`) rather than
          # parked here: an implementation
          # defect is fixed inside this cycle, and a parking item is pushed
          # and opened as a pull request before the park.
          if halt_refutation_token "$(halt_record_path "$sid")"; then
            CONTINUE_CLASS='의도된 park'; CONTINUE_BLOCKED=""; CONTINUE_REFUSED=""
            CONTINUE_MISSING=""; CONTINUE_UNCLOSED=""
            CONTINUE_PARK_REASON="중단 기록"
            CONTINUE_HALT_RECORD=$(halt_record_path "$sid")
            CONTINUE_PARK_RECALL=$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$CONTINUE_HALT_RECORD" 2>/dev/null || true)
            if ! s4_refutation_turn "$seg" "$sid" "$jkey" "$wt" "$cycle" "$files" "$(seg_alias "$seg")" "$branch" \
                   "$att_base" "$seg_base" "$plan_digest"; then
              s4_park_unfinished "$seg"
              return 1
            fi
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          else
            # A halt on open decisions has no answer path on this driver: its
            # reason says how the person carries the decision forward.
            local preason="중단 기록"
            ! halt_step_is_unclosed_decision "$(halt_record_path "$sid")" \
              || preason="중단 기록 — 닫히지 않은 결정 항목: 결정을 문서에 쓰고 런을 새로 연다"
            park "$seg" cone 무효화 "게이트 park" "$preason" "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "$sid")" 2>/dev/null)"
            return 1
          fi ;;
        '공허한 성공')
          # Resume first, a fresh process only for the shape resuming cannot
          # help, then a park under the reason `continue_or_park` names. The
          # continued attempts can write files too, so the escape checks run
          # again on the tree they left.
          # The predicate the continued attempts are judged by includes the
          # residual share, so a continuation that commits again without the
          # missing lines is still not finished. At the cap the cause is read
          # from the LAST attempt judged (`s4_park_unfinished`), not from this
          # first one: in cycle 1 this first attempt is process A and its own
          # reading is always empty.
          CONTINUE_MISSING="$missing"
          CONTINUE_UNCLOSED=""
          [ -z "$uverdict" ] || CONTINUE_UNCLOSED=$(unresolved_closure_pending "$DOC" "$seg")
          if continue_or_park "$sid" "$jkey" "$seg" S4 "$wt" "$retry_prompt" \
               "$unmet" "$(seg_alias "$seg")" \
               -- predicate_implement_share "$branch" "$att_base" "$seg"; then
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          else
            s4_refutation_turn "$seg" "$sid" "$jkey" "$wt" "$cycle" "$files" "$(seg_alias "$seg")" "$branch" \
              "$att_base" "$seg_base" "$plan_digest" || { s4_park_unfinished "$seg"; return 1; }
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          fi ;;
        '거절 종료')
          # One re-attachment of the same session, then a park of this
          # segment's cone under `거절 소진`. Never the crash retry below, and
          # nothing the stage committed is reset. A re-attachment that ended in
          # prose goes on to the continuation, whose cap cause is read as in
          # the arm above.
          CONTINUE_MISSING=""
          CONTINUE_UNCLOSED=""
          if refusal_or_park "$sid" "$jkey" "$seg" S4 "$wt" "$retry_prompt" \
               "$unmet" "$(seg_alias "$seg")" \
               -- predicate_implement_share "$branch" "$att_base" "$seg"; then
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          else
            s4_refutation_turn "$seg" "$sid" "$jkey" "$wt" "$cycle" "$files" "$(seg_alias "$seg")" "$branch" \
              "$att_base" "$seg_base" "$plan_digest" || { s4_park_unfinished "$seg"; return 1; }
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          fi ;;
        '크래시')
          # The same one retry as the arm three lines up, and for a stronger
          # reason. A clean exit with no artifact is evidence the next attempt
          # does the same; a process that DIED says nothing of the kind, and
          # the measurement agrees — of the crashed stages in the committed
          # ledgers, 57.8% succeeded on the very next attempt and 67.0%
          # succeeded on some later one. Those retries all happened, by hand,
          # after a person noticed. Zero here did not prevent the work from
          # being re-bought; it only moved the cost onto a person and onto the
          # wall clock.
          #
          # A crashed stage dies near the end rather than early — median 23.6
          # minutes against 22.3 for a stage that completes — so what a crash
          # throws away is close to a whole stage.
          #
          # The retry is judged as an attempt (`s4_retry`): a process A that
          # died before writing its plan is retried as process A, and its clean
          # end is continued into process B rather than parked as a second
          # crash.
          log "$seg: $class — 1회만 재시도"
          if s4_retry "$sid" "$jkey" "$seg" "$wt" \
               "/cc-cmds:implement-unattended $(doc_arg) \"세그먼트 $seg (사이클 $cycle 재시도) · 선언 파일: $files$(dispatch_surface_note "$seg")$fix_target\"" \
               crash-retry "크래시 2회" "$(seg_alias "$seg")" \
               -- predicate_implement_share "$branch" "$att_base" "$seg"; then
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          else
            s4_refutation_turn "$seg" "$sid" "$jkey" "$wt" "$cycle" "$files" "$(seg_alias "$seg")" "$branch" \
              "$att_base" "$seg_base" "$plan_digest" || { s4_park_unfinished "$seg"; return 1; }
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          fi ;;
        '한도-형상 회수')
          # The driver itself signalled this stage, from the limit-shape arm,
          # because it is boundary idempotent and re-dispatching it is what
          # that arm exists for. One re-dispatch under its own name, and it
          # does not spend the crash retry: a reap is a decision the driver
          # made, not a process that died, and the two must stay countable
          # apart. A second reap parks under the same name rather than falling
          # through to any other arm.
          log "$seg: 한도-형상 회수 ($(cat "$RUN_DIR/$sid.reap-cause" 2>/dev/null)) — 경계에서 1회 재파견"
          # `limit-reclaim` is what leaves the exhausted account out; any other
          # event would sit this lineage back on the account the reap ran from.
          if s4_retry "$sid" "$jkey" "$seg" "$wt" \
               "/cc-cmds:implement-unattended $(doc_arg) \"세그먼트 $seg (사이클 $cycle 한도-형상 회수 후 재파견) · 선언 파일: $files$(dispatch_surface_note "$seg")$fix_target\"" \
               limit-reclaim "한도-형상 회수 후 재파견" "$(seg_alias "$seg")" \
               -- predicate_implement_share "$branch" "$att_base" "$seg"; then
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          else
            s4_refutation_turn "$seg" "$sid" "$jkey" "$wt" "$cycle" "$files" "$(seg_alias "$seg")" "$branch" \
              "$att_base" "$seg_base" "$plan_digest" || { s4_park_unfinished "$seg"; return 1; }
            fileset_escape "$seg" "$files" "$wt" || return 1
            stash_attribution_check "$stash_before" "$branch" "$seg_repo" || { park "$seg" cone 무효화 "게이트 park" "세그먼트 브랜치 귀속 stash 항목"; return 1; }
          fi ;;
        *) park "$seg" cone 무효화 "게이트 park" "종단 부류 $class"; return 1 ;;
      esac
      # The implementation lineage ends here — its row, any retry or
      # continuation of it, and the escape checks are behind it.
      spawn_lineage_release "$sid"
    fi

    # --- S5F LEAD FIX ------------------------------------------------------
    # It answers `cap_rp`, the last `cycle` row's report read at the loop head.
    if [ "$lead_iter" = 1 ]; then
      lead_fix_stage "$seg" "$wt" "$branch" "$cycle" "$cap_rp" "$files" "$stash_before" "$seg_repo" || return 1
    fi

    # --- S5 REVIEW ---------------------------------------------------------
    # The report path is the gate's canonical one — the path its `cycle` arm
    # refuses every other against, numbered by the segment's `cycle` rows.
    local rp
    rp=$(run_gate_call gate_review_report_path "$seg" 2>/dev/null) && [ -n "$rp" ] \
      || { park "$seg" cone 무효화 "게이트 park" "정본 리뷰 리포트 경로를 게이트에서 얻지 못했다"; return 1; }
    mkdir -p "$(dirname "$rp")"
    sid="S5:$seg:$cycle"
    # THE REVIEW'S SCOPE TRAVELS ON THE DISPATCH LINE, the same way the
    # implementation arm's declared file set already does two stages up. Without
    # it the review derives its own base — `gh pr view … baseRefName`, or the
    # default branch — and a segment branched from a base that has since moved
    # is diffed against the wrong tree. That failure is silent: the report is
    # well-formed, the findings are real findings about the wrong diff, and
    # nothing in the run says which tree was read. `선언 파일 집합` is the other
    # half of the same gap — git can say which files changed, and only the
    # declaration says which ones were supposed to.
    #
    # Both flags are OMITTED rather than passed empty when their value is
    # unavailable. A flag whose value is missing consumes the next token, so
    # `--base-sha --declared-files …` would hand the review the literal string
    # `--declared-files` as a base sha and then lose the file set entirely.
    # `pre_head` AND NOT A FRESH `base_sha`. The comment above names a base that
    # moved as the failure this flag exists to prevent, and re-deriving here
    # reads whatever the base is NOW — which in that exact situation is the
    # wrong value, so the flag would be rejected as a non-ancestor and the arm
    # would fall back to the derivation it was added to replace. The branch
    # point is already fixed in this function and already trusted by the
    # implementation predicate.
    #
    # WHY NOT `pre_head`, WHICH THIS LINE USED TO SEND. On a resumed run
    # `wt_create` hands back an existing worktree, so `pre_head` is that tree's
    # current HEAD rather than the branch point — and being an ancestor of the
    # branch head, it PASSES the `--is-ancestor` guard every review arm runs.
    # The guard does not fire, no fallback happens, and the review silently sees
    # only the commits this run added while the previous run's work leaves the
    # diff. The declared-file comparison narrows with it.
    #
    # That is the opposite of the rebase limit, and the two must not be written
    # as one sentence: after a rebase the value is NOT an ancestor, so the guard
    # FAILS and the arm falls back — loud, and not exposure. Putting them
    # together let the harmless case stand as the reason to ignore the harmful
    # one.
    local rscope=""
    [ -z "$seg_base" ] || rscope=" --base-sha $seg_base"
    [ -z "$files" ] || rscope="$rscope --declared-files \"$files\""
    # Past the cap the review is the re-check: it reads the lead fix's record
    # beside the cap report — `재구현` in its place after a re-implementation —
    # and judges each of that report's items again, on top of the full review
    # it always does.
    [ -z "$cap_rp" ] || rscope="$rscope --recheck $cap_rp"
    # ONE MORE REVIEW, NEVER TWO. A report the row cannot take in one of the two
    # shapes `review_redo_reason` names is answered by dispatching this cycle's
    # review once more, to a report path of its own — the first report still
    # carries the termination predicate, so on the same path a second review
    # that died would read as finished. The second report is judged as it
    # stands.
    local redo="" recovered slice_flag review_line
    local tri_in tri_out tri bundle brc p0 p1 rhead rowrc nx elem lanes
    while :; do
      recovered=0
      slice_flag=$(review_slice_flag "$seg")
      [ "$redo" != "다른 슬라이스 몫 거절" ] || slice_flag=""
      src=0
      review_line="/cc-cmds:review-unattended $branch --report-path $rp$slice_flag$rscope$(review_expand_flag) \"설계는 $(doc_arg)\""
      stage_spawn "$sid" "$seg_repo" "$review_line" || src=$?
      if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
        park_router "$seg" "$seg" cone; return 1
      fi
      [ "$src" = "0" ] || (exit "$src")
      stage_wait_all "$sid"
      if predicate_review "$rp"; then pred=0; else pred=1; fi
      rc=$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')
      class=$(classify_termination "$sid" "$rc" "$pred")
      acct=$(stage_account_of "$sid")
      local om ro re transient=""
      om=$(stage_org_moves_of "$sid"); ro=$(stage_reattach_org_of "$sid"); re=$(stage_reattach_ctx_of "$sid")
      # `일시 원인` on a crash row only, by the same reader the gate's row uses.
      # `review_recover` counts these rows for its own re-dispatch bound.
      if [ "$class" = "크래시" ]; then
        transient='아니오'
        if stage_transient_exit "$(stage_log_path "$sid")"; then transient='예'; fi
      fi
      # The session lineage is on THIS row too. The separation rule reads `세션 id`
      # and `부모` from both sides and treats an unrecorded one as a refusal rather
      # than a pass, so a review row without them refused every merge on the fixed
      # graph path; and the gate's `--resume` admits a session only when it appears
      # as this segment's `세션 id`, so a stage cut mid-flight could not be
      # re-attached and had to be paid for again.
      ledger_row 'stage-result' "세그먼트=$seg" "스테이지=S5" "파견 id=$sid" "종료 코드=$rc" \
        "아티팩트 술어 결과=$pred" "실행 버전=$(stage_attempt_pinned "$sid")" \
        "세션 id=$(stage_session_id "$sid")" "부모=$(stage_parent_id)" \
        "압축 창=$(stage_window_of "$sid")" "레인=$(stage_lane_of "$sid")" ${acct:+"계정=$acct"} \
        ${om:+"조직 이동=$om"} ${ro:+"재부착 조직=$ro"} ${re:+"재기록 추정=$re"} "기록자=드라이버" \
        "effort=$(stage_effort_rec_of "$sid")" "서빙 모델=$(stage_served_model_of "$(stage_log_path "$sid")")" \
        "종단 부류=$class" ${transient:+"일시 원인=$transient"} \
        "실패 서명=$(row_signature "$sid" review "$class" - "$rp")"
      absorb_stage_judgment "$sid" "$seg" "$(seg_alias "$seg")"
      if [ "$class" = "거절 종료" ]; then
        # A REFUSED REVIEW TAKES THE REFUSAL'S OWN DISPOSITION, the same one the
        # implement arm above takes: one re-attachment of the same session, then
        # a park of the cone under `거절 소진`. It is not a crash, so it does not
        # go to the crash recovery below, whose `*` arm would park it under
        # `무효화`, a cause the run's termination cannot resolve.
        if ! refusal_or_park "$sid" "$seg" "$seg" S5 "$seg_repo" "$review_line" \
               "리뷰 리포트 $rp 에 종료 술어 줄이 없다" "$(seg_alias "$seg")" \
               -- predicate_review "$rp"; then
          [ "$CONTINUE_CLASS" != "라우터 판정" ] || { park_router "$seg" "$seg" cone "$CONTINUE_PARK_REASON"; return 1; }
          [ -z "$CONTINUE_REFUSED" ] || { park "$seg" cone "거절 소진" "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
          [ -z "$CONTINUE_BLOCKED" ] || { park "$seg" cone 막힘 "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
          park "$seg" cone 무효화 "게이트 park" "$CONTINUE_PARK_REASON" "${CONTINUE_PARK_RECALL:-(없음)}"; return 1
        fi
      elif [ "$class" != "정상 완료" ]; then
        # 2 is the re-dispatch after a dropped connection or a server error
        # (the row's `일시 원인=예`): the same cycle, the same
        # report path and the same line, as a fresh dispatch rather than a
        # `--resume`. It is not `redo` — that one moves to a report path of its
        # own — and the same-signature stop is not on this path at all.
        local rrc=0
        review_recover "$seg" "$cycle" "$sid" "$rp" "$seg_repo" "$branch" "$class" "$cap_rp" || rrc=$?
        if [ "$rrc" = "2" ]; then
          spawn_lineage_release "$sid"
          continue
        fi
        [ "$rrc" = "0" ] || return 1
        recovered=1
      fi
      # The review lineage ends here. After a recovery `review_recover` already
      # released it before the recovery asked the router, so this call finds no
      # record and only logs that.
      spawn_lineage_release "$sid"

      # --- S6 TRIAGE -------------------------------------------------------
      # The triage call reads a copy of the report without its reproduction
      # evidence lines: that text comes from the review target and is unbounded.
      tri_in="$RUN_DIR/log/triage-input-$seg-c$cycle.md"
      { mkdir -p "$RUN_DIR/log" && review_report_drop_evidence <"$rp" >"$tri_in"; } 2>/dev/null \
        || { park "$seg" cone 무효화 "게이트 park" "트리아지 판단 호출 실패 — 입력 사본을 만들지 못했다 ($tri_in)"; return 1; }
      tri_out=$(judgment_call triage "$tri_in") || { park "$seg" cone 무효화 "게이트 park" "트리아지 판단 호출 실패"; return 1; }
      tri=$(judgment_result "$tri_out")
      # THE ROW IS THE REPORT'S, written by the gate. Its P0 and P1 are the
      # report's `발견 요약`, the same numbers the gate's `다음` and the merge rule
      # read; a count the driver cannot get from the report is a park, never a
      # zero — the old `// 0` default turned a judgment that returned no count
      # into a converged cycle.
      brc=0
      lanes=$(printf '%s' "$tri" | jq -c '[.findings[]? | {id:.finding_id, lane:.lane}]' 2>/dev/null) || lanes='[]'
      bundle=$(cycle_gate_bundle "$seg" "$al" "$cycle" "$rp" "$lanes") || brc=$?
      [ -z "$redo" ] || break
      redo=$(review_redo_reason "$bundle" "$recovered" "$slice_flag")
      [ -n "$redo" ] || break
      rp=$(run_gate_call gate_review_report_path "$seg" 2 2>/dev/null) && [ -n "$rp" ] \
        || { park "$seg" cone 무효화 "게이트 park" "정본 리뷰 리포트 경로(-r2)를 게이트에서 얻지 못했다"; return 1; }
      log "$seg: $redo — 사이클 $cycle 의 리뷰를 한 번 더 파견한다 ($rp)"
    done
    p0=$(bundle_val "$bundle" 'P0'); p1=$(bundle_val "$bundle" 'P1')
    rhead=$(bundle_val "$bundle" '리뷰 HEAD'); rowrc=$(bundle_val "$bundle" '행')
    if [ "$brc" = "9" ] || [ "$(bundle_val "$bundle" '요약')" != "정규" ] || [ -z "$rhead" ]; then
      park "$seg" cone 무효화 "게이트 park" "리뷰 리포트 집계 부재${redo:+ — $redo 뒤 다시 파견한 리뷰}"
      return 1
    fi
    # The row left `lane 결정` off to stay under the cap; the run log is where
    # the dropped value survives.
    lane_dropped_warn "$seg" "$cycle" "$lanes" "$(bundle_val "$bundle" 'lane 생략')"
    if [ "$rowrc" != "0" ]; then
      park "$seg" cone 무효화 "게이트 park" "cycle 행 거절(rc=${rowrc:-?})${redo:+ — $redo 뒤 다시 파견한 리뷰}"
      return 1
    fi
    prev_rp="$rp"

    # Severity adjudications are transcribed by the driver — the stage records
    # them in its report and never writes the ledger.
    printf '%s' "$tri" | jq -c '.findings[] | select(.severity_conflict)' 2>/dev/null | while IFS= read -r fx; do
      [ -n "$fx" ] || continue
      ledger_row '자율 승인' "kind=severity" \
        "finding-id=$(printf '%s' "$fx" | jq -r '.finding_id')" \
        "결정=$(printf '%s' "$fx" | jq -r '.severity')" \
        "기각된 대안=$(printf '%s' "$fx" | jq -r '.severity_rejected_alternative')" \
        "근거=$(printf '%s' "$fx" | jq -r '.severity_rationales')"
    done

    # The judgment routes the findings the row counts, so its counts must be the
    # report's. Compared after the row, because the row does not depend on them.
    local tmis trc=0
    tmis=$(triage_count_mismatch "$tri" "$p0" "$p1") || trc=$?
    case "$trc" in
      0) : ;;
      1) park "$seg" cone 무효화 "게이트 park" "트리아지 집계 부재 — $tmis"; return 1 ;;
      *) park "$seg" cone 무효화 "게이트 park" "트리아지 집계 불일치 — $tmis"; return 1 ;;
    esac

    # --- Next disposition --------------------------------------------------
    # `다음` is the gate's, and this is the only place the loop branches on it.
    local drc=0
    review_disposition "$seg" "$al" "$branch" "$wt" "$seg_base" "$plan_digest" "$cycle" \
      "$rhead" "$p1" "$(bundle_val "$bundle" '다음')" "$(bundle_element "$bundle" "$seg")" || drc=$?
    case "$drc" in
      0) converged=1; break ;;
      "$DISPO_FIX") : ;;
      "$DISPO_NEXT") continue ;;   # no remediation step: the next iteration is the ladder's
      *) return 1 ;;
    esac

    # --- S7 REMEDIATE via the ladder --------------------------------------
    local any_park=0 fx
    while IFS= read -r fx; do
      [ -n "$fx" ] || continue
      local fpath fcat flane rung fid
      fpath=$(printf '%s' "$fx" | jq -r '.identity_path')
      fcat=$(printf '%s' "$fx" | jq -r '.identity_category')
      flane=$(printf '%s' "$fx" | jq -r '.lane')
      fid=$(identity_of "$seg" "$fpath" "$fcat")
      rung=$(ladder_bump "$fpath" "$fcat")
      # `세그먼트=` FIRST, because the gate's cone reader needs it on both sides
      # of its identity axis: the anchor lookup matches `세그먼트=<id> |` and the
      # member extraction pulls the id back out of the same field. The driver is
      # the writer of every `problem` row a real run produces, and it omitted the
      # field entirely — so that axis was dead in both directions on live runs
      # while the fixtures, which read rows the gate itself had written, saw a
      # closed loop and passed. The failure direction is under-parking and it is
      # silent: a sibling segment sharing this defect identity keeps going on a
      # refuted premise with nothing in the ledger to say so.
      #
      # First rather than appended, for the same reason the gate puts it first —
      # this writer emits no trailing `prev=`, so a last field has no ` |` after
      # it and the anchor lookup could not match.
      #
      # `생성 등급` is the third reader on this same identity axis and the one the
      # excusal rule consumes. Adding the segment field alone cleared the gate's
      # two cone readers and left this one reading an empty string, so termination
      # condition 3 could never excuse an obligation a real run had created — and
      # a run whose obligations can be neither closed nor excused can never
      # propose `done`. The value is the axis-2 grade of the act that MADE this
      # obligation: the finding comes out of an implement pass and a review pass,
      # and the segment's merge happens only after this ladder is clear, so no act
      # above a worktree write has run when this row is written.
      ledger_row 'problem' "세그먼트=$seg" "동일성=$fid" "현재 단=R$rung" \
        "생성 등급=워크트리쓰기" \
        "payload=$(printf '%s' "$fx" | jq -r '.root_cause_payload')"
      ledger_row '자율 승인' "kind=lane" "결정=$flane" \
        "기각된 대안=$(printf '%s' "$fx" | jq -r '.lane_rationale')" "근거=R$rung"
      case "$rung" in
        99) park "$fid" cone 무효화 "사다리 단 부재" \
              "다음 단이 이 런의 가용 집합($(ladder_available)단) 밖 — 클램프하지 않고 여기서 멈춘다"
            any_park=1 ;;
        4) park "$fid" cone 무효화 "사다리 R4" "재발이 근본 재설계를 소비한 뒤 다시 나타남"; any_park=1 ;;
        2|3)
          sid="S1':$seg:$cycle:$(printf '%s' "$fpath" | tr '/' '-')"
          src=0
          # A deadline park written from inside the wait names the defect, as
          # every other park of this rung does.
          CC_SPAWN_PARK_TARGET="$fid" stage_spawn "$sid" "$(alias_root "$(home_alias)")" "/cc-cmds:design-reconverge $(doc_arg) \"$fpath, $fcat\"" || src=$?
          if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
            park_router "$fid" "$seg" cone; any_park=1; continue
          fi
          [ "$src" = "0" ] || (exit "$src")
          stage_wait_all "$sid"
          # Its lineage ends with the predicate below, whichever way it reads.
          spawn_lineage_release "$sid"
          if predicate_reconverge "$sid"; then
            reconverge_row "$seg" "$sid"
            # The impact payload is an AUDIT record now, not a control signal.
            # What decides whether the plan is stale is a MEASUREMENT of the
            # document, not the model's self-report about it: a self-report
            # cannot be checked against what actually changed, and the field
            # that carried it had no reader at all.
            judgment_call redesign-impact "$(stage_log_path "$sid")" >/dev/null || true
          else
            # Every re-convergence leaves its row, this one under the class it
            # actually ended with, so the guard's walk and the morning reader
            # both see that it ran.
            local rclass
            rclass=$(classify_termination "$sid" "$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')" 1)
            [ "$rclass" != "정상 완료" ] || rclass='공허한 성공'
            reconverge_row "$seg" "$sid" "$rclass"
            park "$fid" cone 무효화 "게이트 park" "재수렴 종단 술어 거짓"; any_park=1
          fi ;;
        *) : ;;   # R1 is the next S4 pass with the finding as its scope directive
      esac
    done <<EOF
$(printf '%s' "$tri" | jq -c '.findings[] | select(.severity=="P0" or .severity=="P1")')
EOF
    [ "$any_park" = "1" ] && { ledger_row 'segment' "id=$seg" "상태=park"; return 1; }
    # Digest comparison, in the place the latch used to be. The old global was
    # set unconditionally and never cleared, so ONE re-convergence anywhere
    # parked every later segment for the rest of the run — it failed safe, but
    # it failed on every run that reached this line.
    local now_digest; now_digest=$(binding_digest)
    if [ -n "$plan_digest" ] && [ "$now_digest" != "$plan_digest" ]; then
      log "$seg: 구속면 다이제스트 이동 ($plan_digest -> $now_digest) — 재계획 필요"
      return 2
    fi
  done

  # A loop that converged goes to the merge gate. One that left without
  # converging is a defect of this loop, not a disposition: past the cap the
  # gate's `다음` walks the ladder until a value that merges, or until its
  # re-check count passes RECHECK_ROUND_CAP and it parks with `리뷰 잔여`, so
  # this park is defensive and names the cap it stopped at.
  if [ "$converged" != 1 ]; then
    park "$seg" cone 무효화 "사이클 예산 소진" "사이클 상한 ${cap} 도달"
    return 1
  fi

  # --- S8 MERGE GATE -------------------------------------------------------
  local recorded_base; recorded_base=$(ledger_last 'segment' '베이스 sha')
  if [ -n "$recorded_base" ] && [ "$recorded_base" != "$(base_sha "$al")" ]; then
    log "$seg: 외부 드리프트 감지 — 충돌 탐지용 로컬 리베이스"
    rebase_onto_base "$seg" "$wt" "$al" || { park "$seg" cone 무효화 "게이트 park" "외부 드리프트 rebase 충돌"; return 1; }
  fi
  if past_deadline; then
    park "$seg" act 막힘 "예산·벽시계" "벽시계 마감 경과 — 머지하지 않는다. 세그먼트는 완성-미착지" \
      "gh -R $(seg_slug "$seg") pr merge $branch"
    run_deadline_end "벽시계 마감 경과 — $seg 를 머지하지 않는다"
    pr_cutpoint_terminal_row "$seg" "$branch"
    return 4
  fi
  local mrc=0; merge_gate "$seg" "$branch" || mrc=$?
  # 2 is the ACT arm: the merge is blocked, everything the segment produced
  # survives, and the run keeps going. Collapsing it into 1 is the eight-site
  # defect this slice exists to fix — one cutpoint typo used to park every
  # segment even though each had reached PR. The apply arm's return 4 below
  # writes no terminal row: the `머지됨` row is already the slice's last.
  if [ "$mrc" = "2" ]; then
    pr_cutpoint_terminal_row "$seg" "$branch"
    return 4
  fi
  [ "$mrc" = "0" ] || return 1

  # --- S9 APPLY ------------------------------------------------------------
  # Runs only when the segment declares one. It consumes NO ladder rung: an
  # apply failure is not a defect recurring, it is a terminal act that did not
  # complete, and feeding it to the ladder would spend rungs meant for defects.
  local arc=0; apply_stage "$seg" || arc=$?
  # 2 is the ACT arm here too — refused before touching anything, so nothing is
  # in an unknown state and no radius is stopped. 1 is 적용 불명, the only RUN
  # scope this driver reaches from a segment. 3 is a target stop: the target's
  # applies stop and nothing else does, and the segment did not land.
  [ "$arc" = "2" ] && return 4
  [ "$arc" = "3" ] && return 5
  [ "$arc" = "0" ] || return 3

  # The worktree stays: the run-complete cleanup removes it once the run ends.
  return 0
}

# ---------------------------------------------------------------------------
# A dispatched stage's emitted judgment, absorbed into the ledger.
#
# A stage holds no gate verb, so a decision it made inside its own turn reaches
# the ledger only as the five judgment markers in its terminal message — and the
# gate reads those only for a stage the GATE recorded (`act --kind skill`). Every
# stage this driver dispatches is recorded by the driver instead, so their
# judgments were acted on and written nowhere: no `자율 승인` row, no approval,
# and the auto-adoption floor never evaluated.
#
# A SEPARATE PROCESS, NEVER A SOURCE INTO THIS SHELL. The gate sources this
# driver from its own head, and loading it re-initializes `RUN_DIR`, `LEDGER`,
# `MANIFEST` and `PATH` — so bringing the gate into the driver's shell would
# quietly overwrite the run state of the very process that called it. The child
# receives the driver's values as arguments and assigns them AFTER sourcing,
# because sourcing is what empties them.
#
# CALLED RIGHT AFTER EVERY `stage-result` ROW OF A DISPATCHED STAGE, not on one
# arm. A judgment lost on an arm that was left out is a failure with no symptom,
# which is the whole of what this closes.
#
# NEVER FATAL. The decision was already applied inside the stage; a child that
# failed to record it is reported, and the caller goes on to the classification
# it would have reached anyway. The absorber reads one judgment per terminal
# message — the stage contract says a stage emits no more than that.
# ---------------------------------------------------------------------------
absorb_stage_judgment() {
  # absorb_stage_judgment <stage-id> <segment> <alias>
  local stage="$1" seg="$2" alias="$3" out gate rc=0
  out=$(stage_log_path "$stage")
  [ -s "$out" ] || return 0
  gate="$ORCH_DIR/gate.sh"
  if [ ! -f "$gate" ]; then
    warn "$stage: 게이트 파일이 없어 스테이지가 방출한 판단을 흡수하지 못했다 — $gate"
    return 0
  fi
  CC_GATE_SOURCE_ONLY=1 bash -c '
    g=$1; out=$2; al=$3; sg=$4; mf=$5; rid=$6; rd=$7; led=$8; gr=$9
    set --
    . "$g" >/dev/null 2>&1 || exit 9  # lint-harness-global-collisions: child-shell
    set +e
    unset CC_GATE_SOURCE_ONLY CC_ORCH_SOURCE_ONLY
    MANIFEST=$mf; RUN_ID=$rid; RUN_DIR=$rd; LEDGER=$led; GRANT=$gr
    res=$( { grep "\"type\":\"result\"" "$out" 2>/dev/null || true; } | tail -1)
    [ -n "$res" ] || exit 0
    gate_absorb_emitted_judgment "$al" "$sg" "$res"
  ' _ "$gate" "$out" "$alias" "$seg" "$MANIFEST" "$RUN_ID" "$RUN_DIR" "$LEDGER" "$GRANT" || rc=$?
  [ "$rc" = "0" ] || warn "$stage: 스테이지가 방출한 판단을 흡수하는 프로세스가 rc=$rc 로 끝났다 — 판단이 원장에 남지 않았을 수 있다"
  return 0
}

# ---------------------------------------------------------------------------
# continue_or_park — what the driver does with a `공허한 성공`, for the
# implement, design and audit stages alike.
#
#   continue_or_park <stage id> <judgment key> <row segment> <row kind> <cwd>
#                    <retry prompt> <unmet predicate> <alias> -- <predicate cmd...>
#
# The judgment key is what every attempt's absorber keys an emitted judgment on,
# and what the open-judgment check below reads: the dispatch id on the
# implement stage (or, on a cycle that re-attached an answer, the stage id that
# raised it, so a re-emission reaches the same approval), and the stage's own
# name on the design and audit stages. The row segment is only the `세그먼트=`
# field of the attempt rows.
#
# Returns 0 when a later attempt completed normally, or, on S4, died after its
# predicate held (`s4_died_after_work`). Returns 1 with
# CONTINUE_PARK_REASON (and CONTINUE_PARK_RECALL for a halt) set, and
# CONTINUE_BLOCKED non-empty when the stage waits on a person rather than
# having failed; the caller parks under its own scope. The predicate command is
# run with the attempt's stage id appended, so a predicate that reads a stream
# reads that attempt's.
#
# RESUME FIRST. A turn that ended in a status report is not a defect a fresh
# process fixes — it loses the context and pays for it again. So the same
# session is resumed with a fixed message naming the unmet predicate, up to
# CONTINUE_MAX times, each one a new attempt with its own row. A fresh process
# is kept for the one shape resuming cannot help: no transcript, or zero turns.
# A stage whose own judgment is still open — one keyed on the judgment key, not
# any open question in its segment or run — is waiting on a person and is not
# continued.
#
# AN ATTEMPT MADE HERE THAT DIES IS NOT RETRIED. A crash or limit class reaches
# here only as the end of an attempt this function made, never as the caller's
# input. On S4 that is where cycle 1's process B runs, since it is always the
# continuation of process A, so a B that committed and wrote its result lines
# before dying is accepted on the predicate like any S4 retry. One that died
# without its work parks: the segment's one crash retry belongs to the first
# attempt's crash arm, and a continued attempt is already past the first, so
# granting another here would give a chain of continuations a retry each.
#
# THE PARK REASON SAYS WHAT HAPPENS NEXT, AND ONLY THAT. The run does not
# continue the stage and does not wait: the caller parks it `막힘` under its
# own scope.
# Nothing on this driver carries the answer back to a parked stage.
# `answered_judgment_stage` reads an answer only in the next implement cycle of
# a segment that was NOT parked; a parked segment is not dispatched again in
# this run, a same-run-id invocation is refused by `check_inflight`, and a new
# run id cannot find the stream that asked. So the reason names the approval
# and says a person relaunches the stage to act on the answer; it names no
# resume command, because this driver cannot name one that would run.
# ---------------------------------------------------------------------------
continue_or_park() {
  local sid="$1" jkey="$2" rseg="$3" rkind="$4" cwd="$5" retry_prompt="$6" unmet="$7" alias="$8"
  shift 8
  [ "${1:-}" = "--" ] && shift
  local sess turns n unmet0="$unmet"
  # The class is cleared here too: a `라우터 판정` left by an earlier call would
  # send this call's park through the router helper.
  # CONTINUE_MISSING is NOT cleared on entry: it holds the caller's reading of
  # the attempt before this call, which stands as the cap cause when this call
  # dispatches nothing. Each attempt below clears it before it is judged, so a
  # predicate that does not set it leaves it empty.
  CONTINUE_CLASS=""
  CONTINUE_BLOCKED=""
  CONTINUE_REFUSED=""
  CONTINUE_PARK_REASON=""
  CONTINUE_PARK_RECALL=""
  CONTINUE_HALT_RECORD=""
  while :; do
    if stage_open_judgment "$jkey"; then
      log "$sid: 공허한 성공 — 이 스테이지가 낸 판단 승인 $OPEN_JUDGMENT_ID 가 대기 중이라 계속하지 않는다"
      CONTINUE_BLOCKED=1
      case "$rkind" in
        S4) CONTINUE_PARK_REASON="판단 승인 대기 $OPEN_JUDGMENT_ID — 이 런은 이 스테이지를 계속하지 않고 여기서 멈추며, 이 런 안에서 이 세그먼트를 다시 디스패치하지 않는다. 이 드라이버에는 멈춘 스테이지에 답을 되돌리는 경로가 없으므로, 답을 반영하려면 사람이 이 세그먼트를 다시 띄운다" ;;
        *)  CONTINUE_PARK_REASON="판단 승인 대기 $OPEN_JUDGMENT_ID — 이 런은 이 스테이지를 계속하지 않고 여기서 멈춘다. 이 드라이버에는 멈춘 스테이지에 답을 되돌리는 경로가 없으므로, 답을 반영하려면 사람이 이 스테이지를 다시 띄운다" ;;
      esac
      return 1
    fi
    sess=$(stage_session_id_strict "$sid")
    turns=$(stream_last_num_turns "$(stage_log_path "$sid")")
    # A MALFORMED HALT RECORD is what this attempt left unmet when it left one:
    # the moved record's path, which every message and reason below carries
    # instead of the kind's unmet predicate, so a person can find the original.
    local fmt=""
    fmt=$(halt_record_settle_malformed "$sid" 2>/dev/null || true)
    if [ -z "$sess" ] || ! transcript_of_session "$sess" "$sid" >/dev/null || [ "${turns:-0}" = "0" ]; then
      # The base-defect shape: nothing to resume into. One fresh process, then
      # a park under its own reason.
      log "$sid: 공허한 성공 — 트랜스크립트가 없거나 0턴이라 새 프로세스로 1회만 재시도"
      STAGE_RESUME=""
      CONTINUE_MISSING=""
      CONTINUE_UNCLOSED=""
      local rprompt="$retry_prompt"
      [ -z "$fmt" ] || rprompt="$retry_prompt"$'\n\n'"$(halt_record_format_message "$fmt")"
      CC_SPAWN_EVENT=hollow-retry continue_attempt "$sid.retry" "$jkey" "$rseg" "$rkind" "$cwd" "$rprompt" "$alias" -- "$@"
      case "$CONTINUE_CLASS" in
        '정상 완료') return 0 ;;
        '의도된 park') return 1 ;;
        '라우터 판정') CONTINUE_BLOCKED=1; return 1 ;;
        *)
          ! s4_died_after_work "$rkind" || return 0
          CONTINUE_PARK_REASON="재시도 소진 — 새 프로세스 재시도도 종단 부류 $CONTINUE_CLASS"; return 1 ;;
      esac
    fi
    # Two attempts of this dispatch that ended with one signature, cause not
    # `-`, would only spend the next continuation on the same wall: the chain
    # stops as it does at the cap, with the reason and the signature named.
    local fsig
    if fsig=$(same_failure_rows "| 파견 id=$sid |"); then
      CONTINUE_PARK_REASON="계속 소진 — 같은 실패 사유: 직전 시도와 실패 서명이 같다 ($fsig)${fmt:+ · 중단 기록 형식 결함 — $fmt}"
      return 1
    fi
    if [ "$(continue_count "$sid")" -ge "$CONTINUE_MAX" ]; then
      CONTINUE_PARK_REASON="계속 소진 — 같은 세션을 계속 메시지로 ${CONTINUE_MAX}회 재개했으나 산출물이 없다${fmt:+ · 중단 기록 형식 결함 — $fmt}"
      return 1
    fi
    n=$(continue_spend "$sid")
    log "$sid: 공허한 성공 — 같은 세션 $sess 를 계속 메시지로 재개 ($n/$CONTINUE_MAX)"
    STAGE_RESUME="$sess"
    CONTINUE_MISSING=""
    CONTINUE_UNCLOSED=""
    local cmsg
    if [ -n "$fmt" ]; then cmsg=$(halt_record_format_message "$fmt"); else cmsg=$(continue_message "$unmet"); fi
    STAGE_RESUME_DISPATCH=$retry_prompt CC_SPAWN_EVENT=resume continue_attempt "$sid" "$jkey" "$rseg" "$rkind" "$cwd" "$cmsg" "$alias" -- "$@"
    # The next message says what THIS attempt left unmet: the open decisions
    # when those block the plan, the residual headings when those are what is
    # missing, otherwise the caller's own text.
    if [ -n "${CONTINUE_UNCLOSED:-}" ]; then
      unmet=$(unclosed_unmet_message "$CONTINUE_UNCLOSED")
    elif [ -n "$CONTINUE_MISSING" ]; then
      unmet=$(residual_unmet_message "$CONTINUE_MISSING")
    else
      unmet="$unmet0"
    fi
    case "$CONTINUE_CLASS" in
      '정상 완료') return 0 ;;
      '의도된 park') return 1 ;;
      '라우터 판정') CONTINUE_BLOCKED=1; return 1 ;;
      '공허한 성공') : ;;
      # A continued session can end in a refusal too; it takes the refusal's
      # own single re-attachment, counted on the same ledger rows.
      '거절 종료')
        refusal_or_park "$sid" "$jkey" "$rseg" "$rkind" "$cwd" "$retry_prompt" "$unmet" "$alias" -- "$@"
        return $? ;;
      *)
        ! s4_died_after_work "$rkind" || return 0
        CONTINUE_PARK_REASON="종단 부류 $CONTINUE_CLASS"; return 1 ;;
    esac
  done
}

continue_attempt() {
  # continue_attempt <dispatch id> <judgment key> <row segment> <row kind> <cwd>
  #                  <prompt> <alias> -- <predicate cmd...>
  # One attempt of `continue_or_park`: dispatch (resuming when the caller set
  # STAGE_RESUME), classify, write its own `stage-result` row, absorb a judgment
  # it emitted under the judgment key. Leaves the class in CONTINUE_CLASS, the
  # predicate's own result (0 held) in CONTINUE_PRED, and the halt reason and
  # recall command in CONTINUE_PARK_* when it halted.
  local did="$1" jkey="$2" rseg="$3" rkind="$4" cwd="$5" prompt="$6" alias="$7" rc pred acct drc=0
  shift 7
  [ "${1:-}" = "--" ] && shift
  CONTINUE_PRED=1
  rm -f "$RUN_DIR/$did.rc"
  # An audit's continuation carries the pass marker its first dispatch did.
  if [ "$rkind" = "S2" ]; then
    local -x CC_PIPELINE_AUDIT_PASS
    CC_PIPELINE_AUDIT_PASS=$(audit_pass_of S2)
  fi
  dispatch_stage "$did" "$cwd" "$prompt" || drc=$?
  STAGE_RESUME=""
  # A launch the router declined ran nothing, so there is no attempt to
  # classify and no row to write: the class says so, and the caller parks.
  if [ "$drc" = "$STAGE_SPAWN_PARK_RC" ]; then
    CONTINUE_CLASS="라우터 판정"
    CONTINUE_PARK_REASON="$STAGE_SPAWN_PARK_REASON"
    return 0
  fi
  rc=$(cat "$RUN_DIR/$did.rc" 2>/dev/null || printf '1')
  if "$@" "$did"; then pred=0; else pred=1; fi
  CONTINUE_PRED=$pred
  CONTINUE_CLASS=$(classify_termination "$did" "$rc" "$pred")
  acct=$(stage_account_of "$did")
  # An implement attempt's row carries the plan digest it emitted, so the
  # attempt after it is admitted as process B (`stage_plan_sha256`).
  # A process A attempt that met open decisions of its segment is admitted no
  # plan, the plan-file fallback's digest included (`unresolved_closure_verdict`).
  # Process B is read before this attempt's own row is written.
  local psha="" uverdict="" uprocb=0
  if [ "$rkind" = "S4" ]; then
    psha=$(stage_plan_sha256 "$(stage_log_path "$did")" "$rseg")
    segment_process_b "$rseg" && uprocb=1
    if uverdict=$(unresolved_closure_verdict "$CONTINUE_CLASS" "$uprocb" "${DOC:-}" "$rseg"); then
      CONTINUE_CLASS=${uverdict%%$'\n'*}
      psha=""
      unresolved_plan_suppress "$RUN_DIR" "$rseg"
      CONTINUE_UNCLOSED=$(unresolved_closure_pending "${DOC:-}" "$rseg")
    else
      uverdict=""
    fi
  fi
  # One row per attempt. `실행 버전` is the attempt this dispatch pinned — the
  # value the gate writes for its own rows — so "one row per (segment,
  # attempt)" holds on driver rows too. A continued attempt is a resumed launch,
  # and the effort and served model are read from this attempt's own spawn and
  # stream exactly as on the first attempt's row.
  local skind wtp=- clue=""
  skind=$(stage_kind_of "$did")
  case "$skind" in implement|lead-fix) wtp=$cwd ;; esac
  if [ "$CONTINUE_CLASS" = "공허한 성공" ] && [ "$rkind" = "S4" ]; then
    if [ -n "$uverdict" ]; then
      clue=${uverdict#*$'\n'}
    else
      clue=$(residual_share_missing "${DOC:-}" "$rseg" "$RUN_DIR/halt" "$RUN_DIR/$rseg.plan.md" 2>/dev/null || true)
    fi
  fi
  local om ro re
  om=$(stage_org_moves_of "$did"); ro=$(stage_reattach_org_of "$did"); re=$(stage_reattach_ctx_of "$did")
  # An audit's row carries its kind and its skeletal fields, as the first
  # dispatch's row does (`s2_audit_attempt`).
  local akind="" ask="" arq=""
  if [ "$rkind" = "S2" ]; then
    akind=audit
    ask=$(audit_skeleton_fence_skeletal); ask=${ask:-미상}
    arq=$(audit_row_request "$ask" "$CONTINUE_CLASS" S2)
  fi
  local dsf; dsf=$(doc_size_field "$did")
  ledger_row 'stage-result' "세그먼트=$rseg" "스테이지=$rkind" "파견 id=$did" ${akind:+"종류=$akind"} "종료 코드=$rc" \
    ${dsf:+"$dsf"} "아티팩트 술어 결과=$pred" "실행 버전=$(stage_attempt_pinned "$did")" \
    "세션 id=$(stage_session_id "$did")" "부모=$(stage_parent_id)" \
    "압축 창=$(stage_window_of "$did")" "레인=$(stage_lane_of "$did")" ${acct:+"계정=$acct"} \
    ${om:+"조직 이동=$om"} ${ro:+"재부착 조직=$ro"} ${re:+"재기록 추정=$re"} "기록자=드라이버" \
    "effort=$(stage_effort_rec_of "$did")" "서빙 모델=$(stage_served_model_of "$(stage_log_path "$did")")" \
    ${psha:+"plan_sha256=$psha"} ${ask:+"골격급=$ask"} ${arq:+"재수렴 요청=$arq"} "종단 부류=$CONTINUE_CLASS" \
    "실패 서명=$(row_signature "$did" "$skind" "$CONTINUE_CLASS" "$wtp" - "$clue")"
  absorb_stage_judgment "$did" "$jkey" "$alias"
  # A continued audit attempt is an audit attempt too, and leaves its own
  # `감사 공시` row after its row.
  [ "$rkind" != "S2" ] || run_gate_call gate_record_audit_disclosure S2 "$(stage_attempt_pinned "$did")" || true
  # A continued design attempt leaves its own `토론 패스` row after its row.
  [ "$rkind" != "S1design" ] || run_gate_call gate_record_discussion_passes S1design "$(stage_attempt_pinned "$did")" || true
  CONTINUE_HALT_RECORD=""
  if [ "$CONTINUE_CLASS" = "의도된 park" ]; then
    CONTINUE_PARK_REASON="중단 기록"
    CONTINUE_HALT_RECORD=$(halt_record_path "$did")
    CONTINUE_PARK_RECALL=$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$CONTINUE_HALT_RECORD" 2>/dev/null || true)
  fi
}

refusal_count() {
  # refusal_count <row segment> <row kind> — this run's `stage-result` rows of
  # that segment and kind filed `거절 종료`, the row just written included.
  # The ledger is the counter, so a resumed driver keeps counting. A fixed
  # string is a whole-value match here because no value of the class
  # vocabulary has `거절 종료` as a prefix.
  { run_section_rows 'stage-result' || true; } \
    | { grep -F "| 세그먼트=$1 |" || true; } | { grep -F "| 스테이지=$2 |" || true; } \
    | grep -cF '종단 부류=거절 종료' || true
}

# ---------------------------------------------------------------------------
# refusal_or_park — what the driver does with a `거절 종료`, for the implement,
# review and design stages.
#
#   refusal_or_park <stage id> <judgment key> <row segment> <row kind> <cwd>
#                   <retry prompt> <unmet predicate> <alias> -- <predicate cmd...>
#
# The arguments are `continue_or_park`'s, which a re-attachment that ended in
# prose is handed to.
#
# ONE RE-ATTACHMENT PER KEY, counted on the ledger: the first refusal of a
# segment (or of the design step) resumes the same session once with the fixed
# refusal message, and a second one parks the scope with `원인=거절 소진`. Not
# the crash retry: a fresh process starts the stage over, and on a design stage
# it writes over the document the refused stage had already saved. Nothing the
# stage saved is removed here.
#
# Returns 0 when the re-attached attempt completed normally, or, on S4, died
# after its predicate held (`s4_died_after_work`). Returns 1 with
# CONTINUE_PARK_REASON set, and CONTINUE_REFUSED non-empty when the cause is a
# spent refusal; a re-attachment that ended in prose goes on to
# `continue_or_park`, whose own outputs then stand.
# ---------------------------------------------------------------------------
refusal_or_park() {
  local sid="$1" jkey="$2" rseg="$3" rkind="$4" cwd="$5" retry_prompt="$6" unmet="$7" alias="$8"
  shift 8
  [ "${1:-}" = "--" ] && shift
  local sess n
  CONTINUE_CLASS=""
  CONTINUE_BLOCKED=""
  CONTINUE_REFUSED=""
  CONTINUE_PARK_REASON=""
  CONTINUE_PARK_RECALL=""
  CONTINUE_HALT_RECORD=""
  n=$(refusal_count "$rseg" "$rkind")
  if [ "${n:-0}" -ge 2 ]; then
    CONTINUE_REFUSED=1
    CONTINUE_PARK_REASON="거절 소진 — 모델 안전 거절로 ${n}번 끝났다. 재부착은 한 번뿐이라 다시 붙이지 않으며, 저장된 산출물은 그대로 둔다"
    return 1
  fi
  sess=$(stage_session_id_strict "$sid")
  if [ -z "$sess" ]; then
    CONTINUE_REFUSED=1
    CONTINUE_PARK_REASON="거절 소진 — 모델 안전 거절로 끝났고 다시 붙일 세션 id 가 스트림에 없다. 새 프로세스로 처음부터 다시 띄우지 않으며, 저장된 산출물은 그대로 둔다"
    return 1
  fi
  log "$sid: 거절 종료 — 같은 세션 $sess 에 한 번 다시 붙인다"
  STAGE_RESUME="$sess"
  CONTINUE_MISSING=""
  CONTINUE_UNCLOSED=""
  STAGE_RESUME_DISPATCH=$retry_prompt CC_SPAWN_EVENT=resume continue_attempt "$sid" "$jkey" "$rseg" "$rkind" "$cwd" "$(refusal_message)" "$alias" -- "$@"
  # A re-attachment that ended in prose is continued with what IT left unmet.
  if [ -n "${CONTINUE_UNCLOSED:-}" ]; then
    unmet=$(unclosed_unmet_message "$CONTINUE_UNCLOSED")
  elif [ -n "$CONTINUE_MISSING" ]; then
    unmet=$(residual_unmet_message "$CONTINUE_MISSING")
  fi
  case "$CONTINUE_CLASS" in
    '정상 완료') return 0 ;;
    '의도된 park') return 1 ;;
    '라우터 판정') CONTINUE_BLOCKED=1; return 1 ;;
    '거절 종료')
      CONTINUE_REFUSED=1
      CONTINUE_PARK_REASON="거절 소진 — 한 번 다시 붙인 세션이 또 모델 안전 거절로 끝났다. 저장된 산출물은 그대로 둔다"
      return 1 ;;
    '공허한 성공')
      continue_or_park "$sid" "$jkey" "$rseg" "$rkind" "$cwd" "$retry_prompt" "$unmet" "$alias" -- "$@"
      return $? ;;
    *)
      ! s4_died_after_work "$rkind" || return 0
      CONTINUE_PARK_REASON="종단 부류 $CONTINUE_CLASS"; return 1 ;;
  esac
}

s4_died_after_work() {
  # s4_died_after_work <row kind> — true when the S4 attempt `continue_attempt`
  # just judged died (a crash, a limit exit, a reap) AFTER its predicate held:
  # it committed, and on process B its residual share is complete.
  #
  # A RETRY OR CONTINUATION THAT DIED AFTER DOING THE WORK IS ACCEPTED ON THE
  # PREDICATE. Every S4 attempt `continue_attempt` judges — retry, refusal
  # re-attachment, continuation — passes here before it parks. Before
  # retries were judged as attempts, a crash or limit retry was accepted on the
  # commit ladder alone, whatever its exit code; judged by class, a retry that
  # committed and then died is `크래시` (`정상 완료` needs exit 0) and parked as
  # `무효화` a segment whose work is on its branch. Crashes cluster at the end of
  # a stage, after the work, so that is the common shape and not a corner. The
  # class still stands on the row; only the disposition reads the predicate. A
  # process A attempt commits nothing, so it never passes here.
  [ "$1" = "S4" ] && [ "${CONTINUE_PRED:-1}" = "0" ] || return 1
  case "$CONTINUE_CLASS" in
    '크래시'|'한도 종료'|'한도-형상 회수') return 0 ;;
  esac
  return 1
}

s4_attempt_base() {
  # s4_attempt_base <worktree> <segment-start HEAD> <process B 0|1> — the commit
  # an S4 attempt's implement predicate is judged against.
  #
  # A PROCESS A ATTEMPT IS JUDGED AGAINST THE HEAD IT WAS DISPATCHED ON. It
  # emits a plan and commits nothing, so judged against the segment's start it
  # reads the previous cycle's commit as its own: after a re-convergence that
  # left the document unchanged, the plan-only attempt of the next cycle was
  # filed `정상 완료`, the review re-read untouched code and the ladder climbed to
  # its R4 park. Against its own dispatch HEAD it is a `공허한 성공`, continued
  # into process B exactly as in cycle 1, where the two HEADs are the same.
  # Process B keeps the segment's start, so a later cycle that answers its
  # review without a code change still ends as it did before.
  if [ "${3:-0}" = "1" ]; then
    printf '%s' "$2"
  else
    ( cd "$1" && git rev-parse HEAD )
  fi
}

# ---------------------------------------------------------------------------
# s4_retry — the one fresh re-dispatch of an S4 attempt that crashed or was
# reaped at a limit shape.
#
#   s4_retry <stage id> <judgment key> <segment> <cwd> <prompt> <spawn event>
#            <cause> <alias> -- <predicate cmd...>
#
# THE RETRY IS AN ATTEMPT LIKE ANY OTHER: it writes its own `stage-result` row
# carrying the plan digest it emitted (`continue_attempt`), it is judged by the
# predicate the caller passes — the residual share included — and a retry that
# ended in prose or in a refusal goes on to `continue_or_park` or
# `refusal_or_park`. Judged by the commit ladder alone and left without a row,
# a process A retry that ended cleanly had committed nothing by design and
# parked as a second crash, and a process B retry passed on any commit without
# its own result lines.
#
# Returns 0 when the retry, or an attempt after it, completed normally or died
# after its predicate held (`s4_died_after_work`). Returns 1 with the
# CONTINUE_* outputs set; the caller parks with `s4_park_unfinished`.
# ---------------------------------------------------------------------------
s4_retry() {
  local sid="$1" jkey="$2" seg="$3" cwd="$4" prompt="$5" ev="$6" cause="$7" alias="$8"
  shift 8
  [ "${1:-}" = "--" ] && shift
  local unmet="세그먼트 브랜치에 새 커밋도 정지 기록도 없다"
  CONTINUE_CLASS=""
  CONTINUE_BLOCKED=""
  CONTINUE_REFUSED=""
  CONTINUE_PARK_REASON=""
  CONTINUE_PARK_RECALL=""
  CONTINUE_HALT_RECORD=""
  STAGE_RESUME=""
  CONTINUE_MISSING=""
  CONTINUE_UNCLOSED=""
  CC_SPAWN_EVENT=$ev continue_attempt "$sid.retry" "$jkey" "$seg" S4 "$cwd" "$prompt" "$alias" -- "$@"
  if [ -n "${CONTINUE_UNCLOSED:-}" ]; then
    unmet=$(unclosed_unmet_message "$CONTINUE_UNCLOSED")
  elif [ -n "$CONTINUE_MISSING" ]; then
    unmet=$(residual_unmet_message "$CONTINUE_MISSING")
  fi
  case "$CONTINUE_CLASS" in
    '정상 완료') return 0 ;;
    '의도된 park') return 1 ;;
    '라우터 판정') CONTINUE_BLOCKED=1; return 1 ;;
    '공허한 성공')
      continue_or_park "$sid.retry" "$jkey" "$seg" S4 "$cwd" "$prompt" "$unmet" "$alias" -- "$@"
      return $? ;;
    '거절 종료')
      refusal_or_park "$sid.retry" "$jkey" "$seg" S4 "$cwd" "$prompt" "$unmet" "$alias" -- "$@"
      return $? ;;
    *)
      ! s4_died_after_work S4 || return 0
      CONTINUE_PARK_REASON="$cause — 재시도도 종단 부류 $CONTINUE_CLASS"; return 1 ;;
  esac
}

s4_park_unfinished() {
  # s4_park_unfinished <segment> — park an S4 attempt chain that did not finish,
  # under the cause the CONTINUE_* outputs of the last call name. Always returns
  # 1. The cap cause is read from the LAST attempt judged (CONTINUE_MISSING): a
  # segment whose result lines are what is missing parks `막힘`, because the code
  # is there and a person can write the lines, which is not an invalidation. A
  # segment whose open decisions are what blocks the plan (CONTINUE_UNCLOSED)
  # parks `막힘` too: no halt record stands for a person to answer, so the reason
  # says how the decision is carried forward.
  local seg="$1"
  [ "$CONTINUE_CLASS" != "라우터 판정" ] || { park_router "$seg" "$seg" cone "$CONTINUE_PARK_REASON"; return 1; }
  [ -z "$CONTINUE_REFUSED" ] || { park "$seg" cone "거절 소진" "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
  [ -z "$CONTINUE_BLOCKED" ] || { park "$seg" cone 막힘 "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
  [ -z "${CONTINUE_UNCLOSED:-}" ] || [ "$CONTINUE_CLASS" = "의도된 park" ] \
    || { park "$seg" cone 막힘 "게이트 park" "$CONTINUE_PARK_REASON — $(unclosed_unmet_message "$CONTINUE_UNCLOSED") — 문서에 결정을 쓰고 런을 새로 연다"; return 1; }
  [ -z "$CONTINUE_MISSING" ] || [ "$CONTINUE_CLASS" = "의도된 park" ] \
    || { park "$seg" cone 막힘 "게이트 park" "$CONTINUE_PARK_REASON — $(residual_unmet_message "$CONTINUE_MISSING")"; return 1; }
  # A REFUTATION STOP IS ROUTED BEFORE IT IS PARKED. The implementation fixes
  # its record asks for were dispatched before this call (`s4_refutation_turn`),
  # so what reaches here is the gate's last decision: a parking item goes to
  # `refutation_park` with the context that call recorded for this segment, and
  # a re-convergence or an undecidable branch parks as before, the branch named
  # in the reason. A decision that call already took on this very record is
  # used as it stands rather than asked of the gate a second time.
  if [ "$CONTINUE_CLASS" = "의도된 park" ] && [ -n "${CONTINUE_HALT_RECORD:-}" ] \
     && { { [ "${S4_RF_SEG:-}" = "$seg" ] && [ "${REFUTATION_RECORD:-}" = "$CONTINUE_HALT_RECORD" ] \
            && [ -n "${REFUTATION_BRANCH:-}" ]; } \
          || refutation_hook "$seg" "$CONTINUE_HALT_RECORD"; }; then
    if [ "$REFUTATION_BRANCH" = 파킹 ] && [ "${S4_RF_SEG:-}" = "$seg" ]; then
      refutation_park "$seg" "$S4_RF_ALIAS" "$S4_RF_BRANCH" "$S4_RF_WT" "$S4_RF_SBASE" "$S4_RF_PDIG"
      return 1
    fi
    park "$seg" cone 무효화 "게이트 park" "$CONTINUE_PARK_REASON — 반증 갈래 $REFUTATION_BRANCH ($REFUTATION_REASON)" \
      "${CONTINUE_PARK_RECALL:-(없음)}"
    return 1
  fi
  park "$seg" cone 무효화 "게이트 park" "$CONTINUE_PARK_REASON" "${CONTINUE_PARK_RECALL:-(없음)}"
  return 1
}

# The segment context `s4_refutation_turn` records for `s4_park_unfinished`,
# which holds only the segment id, to park a refutation's parking item with.
S4_RF_SEG="" S4_RF_ALIAS="" S4_RF_BRANCH="" S4_RF_WT="" S4_RF_SBASE="" S4_RF_PDIG=""

halt_refutation_token() {
  # halt_refutation_token <record> — 0 when the record's `**스텝**` begins with
  # one of the four refutation stop tokens of an implement stage.
  case "$(sed -n 's/^\*\*스텝\*\*: //p' "$1" 2>/dev/null | sed -n '1p')" in
    'Step 1.5d'*|'Step 3 구현 중 반증'*|'Step 3 구현 결함 반증'*|'Step 1.5a 반증 대기'*) return 0 ;;
  esac
  return 1
}

refutation_hook() {
  # refutation_hook <segment> <record> — when the record is a refutation stop,
  # asks the gate's `gate_refutation_route` for its branch and returns 0 with
  # REFUTATION_BRANCH, REFUTATION_REASON, REFUTATION_ITEM and REFUTATION_RECORD
  # set; 1, touching nothing else, for any other record. A call that fails or
  # names no branch is `판정 불가`, as on the routing shift's side.
  local seg=$1 rec=$2 out=""
  REFUTATION_BRANCH=""; REFUTATION_REASON=""; REFUTATION_ITEM=""; REFUTATION_RECORD=$rec
  [ -f "$rec" ] && halt_refutation_token "$rec" || return 1
  out=$(run_gate_call gate_refutation_route "$seg" "$rec" "${DOC:-}" 2>/dev/null) || out=""
  REFUTATION_BRANCH=$(bundle_val "$out" '갈래')
  REFUTATION_REASON=$(bundle_val "$out" '사유')
  REFUTATION_ITEM=$(bundle_val "$out" '항목')
  if [ -z "$REFUTATION_BRANCH" ]; then
    REFUTATION_BRANCH='판정 불가'
    REFUTATION_REASON='결정 함수가 갈래를 내지 않음'
  fi
  log "$seg: 반증 중단 기록 $rec — 갈래 $REFUTATION_BRANCH ($REFUTATION_REASON)"
  return 0
}

# ---------------------------------------------------------------------------
# s4_refutation_turn — the implementation fixes a `Step 3 구현 결함 반증`
# record asks for, inside the same cycle, before an unfinished S4 attempt chain
# is parked.
#
#   s4_refutation_turn <segment> <stage id> <judgment key> <cwd> <cycle>
#                      <declared files> <alias> <branch> <attempt base>
#                      <segment base sha> <plan digest>
#
# While the last attempt ended `의도된 park` on a refutation record the gate
# decides `구현 수정` for, a new dispatch `<stage id>.fix<k>` goes out. Each is
# a unit of its own toward the item's allowance, and it writes no `cycle` row:
# the defect is the stage's own code, not a review's finding. Its line names
# the record in the tail `· 수정 대상: <record> 의 R<n> 구현 결함`, in place of
# a review fix's tail. A fix that stops on another implementation defect goes
# round again until the gate's decision is something else (`구현 결함 수정
# 한도` on the item's third unit).
#
# Returns 0 when a fix completed, the caller then going on as after any
# finished attempt. Returns 1 with the CONTINUE_* outputs of the last attempt
# set and the segment's context recorded, and the caller parks with
# `s4_park_unfinished`, which takes a parking item to `refutation_park`.
# ---------------------------------------------------------------------------
s4_refutation_turn() {
  local seg="$1" sid="$2" jkey="$3" wt="$4" cycle="$5" files="$6" al="$7" branch="$8" abase="$9"
  local k=0 did prompt unmet da
  S4_RF_SEG=$seg; S4_RF_ALIAS=$al; S4_RF_BRANCH=$branch; S4_RF_WT=$wt
  S4_RF_SBASE=${10}; S4_RF_PDIG=${11}
  # THE DRIVER BOUNDS THE TURN ITSELF. The gate parks on an item's third unit,
  # but it counts only the records whose header binds to the segment; a fix
  # whose record it cannot bind would leave its count where it was and the
  # turn going round. Two fixes after the first attempt are the same three
  # units, and a decision still reading `구현 수정` after them parks with that
  # branch named in the reason.
  while [ "$k" -lt 2 ] && [ "$CONTINUE_CLASS" = "의도된 park" ] && [ -n "${CONTINUE_HALT_RECORD:-}" ] \
        && refutation_hook "$seg" "$CONTINUE_HALT_RECORD" && [ "$REFUTATION_BRANCH" = '구현 수정' ]; do
    k=$((k + 1))
    did="$sid.fix$k"
    # The finished attempts hand their leases back first: a fix is a new lineage
    # to the router, and they would otherwise count against its admission.
    spawn_lineage_release "$sid"
    da=$(doc_arg)
    prompt="/cc-cmds:implement-unattended $da \"세그먼트 $seg (사이클 $cycle) · 선언 파일: $files$(dispatch_surface_note "$seg") · 수정 대상: $REFUTATION_RECORD 의 $REFUTATION_ITEM 구현 결함\""
    log "$seg: 구현 결함 반증 ($REFUTATION_ITEM) — $did 로 구현 수정 재파견"
    unmet="세그먼트 브랜치에 새 커밋도 정지 기록도 없다"
    CONTINUE_CLASS=""; CONTINUE_BLOCKED=""; CONTINUE_REFUSED=""
    CONTINUE_PARK_REASON=""; CONTINUE_PARK_RECALL=""; CONTINUE_HALT_RECORD=""
    CONTINUE_MISSING=""; CONTINUE_UNCLOSED=""
    STAGE_RESUME=""
    CC_SPAWN_EVENT=first continue_attempt "$did" "$jkey" "$seg" S4 "$wt" "$prompt" "$al" \
      -- predicate_implement_share "$branch" "$abase" "$seg"
    if [ -n "${CONTINUE_UNCLOSED:-}" ]; then
      unmet=$(unclosed_unmet_message "$CONTINUE_UNCLOSED")
    elif [ -n "$CONTINUE_MISSING" ]; then
      unmet=$(residual_unmet_message "$CONTINUE_MISSING")
    fi
    case "$CONTINUE_CLASS" in
      '정상 완료') return 0 ;;
      '의도된 park') : ;;
      '라우터 판정') CONTINUE_BLOCKED=1; return 1 ;;
      '공허한 성공')
        if continue_or_park "$did" "$jkey" "$seg" S4 "$wt" "$prompt" "$unmet" "$al" \
             -- predicate_implement_share "$branch" "$abase" "$seg"; then
          return 0
        fi ;;
      '거절 종료')
        if refusal_or_park "$did" "$jkey" "$seg" S4 "$wt" "$prompt" "$unmet" "$al" \
             -- predicate_implement_share "$branch" "$abase" "$seg"; then
          return 0
        fi ;;
      *)
        ! s4_died_after_work S4 || return 0
        CONTINUE_PARK_REASON="구현 결함 수정 파견의 종단 부류 $CONTINUE_CLASS"; return 1 ;;
    esac
  done
  return 1
}

# ---------------------------------------------------------------------------
# refutation_park — the `파킹` branch of a refutation stop.
#
#   refutation_park <segment> <alias> <branch> <worktree> <base sha> <plan digest>
#
# The branch is pushed and a pull request opened, so the work the stage
# committed reaches a person, and the segment is parked `막힘` with the
# decision's reason and the pull request. A branch no commit ahead of its base
# has nothing to show: the push and the pull request are skipped and the reason
# says so. A pull request already open on the branch is not opened again. A
# push or a pull request that fails does not hold the park back; the failure
# goes into `근거`, as `residual_park` does with its issue. Always returns 1.
# ---------------------------------------------------------------------------
refutation_park() {
  local seg="$1" al="$2" branch="$3" wt="$4" sbase="$5" pdig="$6"
  local slug root ahead pr="" u="" why="" skip="" out t f bb item reason
  item=${REFUTATION_ITEM:--}
  reason=${REFUTATION_REASON:-"반증 파킹 — $item"}
  slug=$(alias_slug "$al")
  ahead=$(run_gate_call gate_segment_ahead_count "$seg" 2>/dev/null) || ahead='미상'
  if [ "$ahead" = "0" ]; then
    skip="앞선 커밋 없음 — push·PR 생략"
  else
    root=$(seg_root "$seg") || root=""
    if authorized push; then
      if [ -z "$root" ] || ! ( cd "$root" && GIT_TERMINAL_PROMPT=0 git push origin "$branch" ) >/dev/null 2>&1; then
        why="push 실패"
      fi
    fi
    if [ -z "$why" ] && authorized PR; then
      pr=$(gh_q "$slug" pr list --head "$branch" --json number --jq '.[0].number' || printf '')
      case "$pr" in ''|*[!0-9]*) pr="" ;; esac
      if [ -z "$pr" ]; then
        out=$(run_gate_call gate_refutation_pr_body "$seg" "${REFUTATION_RECORD:-}" "$item" "$reason" 2>/dev/null) || out=""
        t=$(bundle_val "$out" '반증 제목'); f=$(bundle_val "$out" '반증 본문 파일')
        bb=$(base_branch "$al" 2>/dev/null) || bb=""
        bb=${bb#origin/}
        if [ -z "$t" ] || [ ! -f "$f" ] || [ -z "$bb" ]; then
          why="PR 본문 생성 거절"
        else
          u=$(gh_q "$slug" pr create --head "$branch" --base "$bb" --title "$t" --body-file "$f" | tail -1) || u=""
          case "$u" in
            https://*/pull/*) pr=${u##*/} ;;
            *) why="PR 생성 실패${GH_STDERR:+ — $GH_STDERR}" ;;
          esac
        fi
      fi
    fi
  fi
  if [ -n "$pr" ]; then
    ledger_row 'segment' "id=$seg" "상태=실행중" "브랜치=$branch" "PR=$pr" "레포=$slug" \
      "베이스 sha=$sbase" "워크트리=$wt" "plan-binding-digest=$pdig"
  fi
  ledger_row 'segment' "id=$seg" "상태=park"
  park "$seg" cone 막힘 "$reason${pr:+ — PR #$pr}" "반증 중단 기록 ${REFUTATION_RECORD:-(없음)}" "(없음)" "" \
    "반증 갈래 파킹${skip:+ · $skip}${why:+ · $why}"
  return 1
}

# ---------------------------------------------------------------------------
# S0 — the first step of a `P0잔존` successor, before the design arm.
#
# The predecessor ended with segments parked at the re-check cap and P0 left.
# This step reads that ending from the predecessor's own ledger, picks how the
# run takes the work up — re-converge the document on those findings, or set
# it aside and design again from the interview record — and carries the choice
# out. Everything after it is the ordinary graph: a re-converged document is
# there and audited, so design and audit are skipped as usual; a document set
# aside is absent, so the design arm designs and the audit audits.
#
# THE CHOICE IS A JUDGMENT ONLY WHEN THERE IS ONE TO MAKE. Redesign needs a
# design stage that reads the interview record, so it is offered only when the
# plan requires design, the manifest carries the interview record row and the
# design skill is the discussion or the lead-only one. Otherwise the run
# re-converges, without a call, and the selection row says why.
#
# AN ANSWER THAT CANNOT BE USED STOPS THE RUN, AND SO DOES `사람`. A failed
# call, a missing structured answer, a value outside the closed set, an input
# over the cap, an unreadable predecessor ledger or report: the run parks at
# run scope here and ends `해당없음`, an ending that goes to a person. An
# answer that can be read is carried out as given.
#
# A RESUMED RUN DOES NOT ASK AGAIN. The selection row is the record of the
# choice; with it present the judgment is not called, and each step already
# done — a re-convergence that ended normally, a move, a copy — is not done
# again.
#
# The cap is the input's bytes. `judgment_call` spreads the prompt and the input
# into ONE `-p` argument, and Linux caps one argument at 131072 bytes on top of
# the whole-argv `ARG_MAX`; the cap leaves the prompt and a margin below that.
# A design document bigger than the cap always stops the judgment, which is the
# price of the bound.
# ---------------------------------------------------------------------------
readonly REKICK_BRANCH_INPUT_MAX=112000

manifest_provenance_field() {
  # manifest_provenance_field <key> — that field of the first `사전 인가` row
  # carrying `이어받은 런=`, the provenance row a re-kickoff writes. Prints
  # nothing and returns 1 when there is no such row or the row lacks the field.
  local r v
  r=$({ manifest_preauth_rows || true; } | { grep -F '| 이어받은 런=' || true; } | sed -n 1p)
  [ -n "$r" ] || return 1
  v=$(manifest_row_fields "$r" "$1")
  [ -n "$v" ] || return 1
  printf '%s' "$v"
}

rekick_branch_row() {
  # The last `kind=rekick-branch` selection row of this run, or nothing.
  { run_section_rows '자율 승인' || true; } | { grep -F '| kind=rekick-branch |' || true; } | tail -1
}

rekick_redesign_allowed() {
  # Prints nothing and returns 0 when a redesign may be chosen; prints why not
  # and returns 1 otherwise.
  local skill
  [ "$(manifest_plan_field '.design_required')" = "true" ] \
    || { printf '계획의 design_required 가 참이 아니다'; return 1; }
  [ -n "$(manifest_interview_row)" ] \
    || { printf '매니페스트에 사전 인가 인터뷰 기록 행이 없다'; return 1; }
  skill=$(manifest_design_skill)
  case "$skill" in
    design-discuss-unattended|design-solo-unattended) return 0 ;;
  esac
  printf '설계 스킬이 %s 로 풀린다 — 재설계는 토론·단독 무인 스킬만 받는다' "$skill"
  return 1
}

manifest_interview_row() {
  { manifest_preauth_rows || true; } | { grep -F '| 인터뷰 기록=' || true; } | sed -n 1p
}

review_report_drop_evidence() {
  # review_report_drop_evidence — stdin to stdout without the P0 reproduction
  # evidence of a review report: every line of four spaces then one of the
  # five evidence keys (`- **재현 명령**:` `- **재현 스크립트**:` `- **재현 출력**:`
  # `- **재현 예외**:` `- **경로 추적**:`), and the six-space lines that follow
  # it up to the first line that does not start with six spaces. That text
  # comes from the review target and its size is unbounded, so no model call
  # takes it. An `이월 본문` body does not follow an evidence key and stays.
  LC_ALL=C awk '
    /^    - \*\*(재현 명령|재현 스크립트|재현 출력|재현 예외|경로 추적)\*\*:/ { body = 1; next }
    body && /^      / { next }
    { body = 0; print }'
}

rekick_p0_report_section() {
  # rekick_p0_report_section <report> — the report's P0 section, heading to the
  # next `## ` heading, without its reproduction evidence lines
  # (review_report_drop_evidence); every other line verbatim.
  LC_ALL=C awk 'index($0, "## \360\237\224\264 P0") == 1 { on = 1; print; next }
       on && /^## / { exit }
       on { print }' "$1" | review_report_drop_evidence
}

rekick_branch_input() {
  # rekick_branch_input <selector output> <predecessor ledger> — the judgment's
  # input text on stdout: one section per P0 segment, then the interview
  # record and the design document, both verbatim.
  local sel="$1" pled="$2" sid rep sec nd ni lv done_rv irow ipath
  while IFS='	' read -r sid rep; do
    [ -n "$sid" ] || continue
    sec=$(rekick_p0_report_section "$rep")
    # The sub-line spelling of the review report template, the one the gate's
    # report parser counts too.
    nd=$(printf '%s\n' "$sec" | grep -cE '^    - \*\*결함 수준\*\*: 설계 — .' || true)
    ni=$(printf '%s\n' "$sec" | grep -cE '^    - \*\*결함 수준\*\*: 구현 — .' || true)
    if [ "${nd:-0}" = "0" ] && [ "${ni:-0}" = "0" ]; then lv="없음"; else lv="설계 ${nd} · 구현 ${ni}"; fi
    done_rv=$(awk -v s="| 세그먼트=$sid |" '
      index($0, "- `stage-result` ") == 1 && index($0, s) && index($0, "| 종류=reconverge |") \
        && !/\| 차단=파견 전( \||$)/ { f = 1 }
      END { print (f ? "있음" : "없음") }' "$pled" 2>/dev/null || printf '없음')
    printf '## segment %s\n\n리포트: %s\n결함 수준별 수: %s\n앞 런의 재수렴: %s\n\n%s\n\n' "$sid" "$rep" "$lv" "$done_rv" "$sec"
  done <<EOF
$sel
EOF
  irow=$(manifest_interview_row)
  ipath=$(manifest_row_fields "$irow" '인터뷰 기록')
  printf '## interview record\n\n'
  cat "$(dirname "$MANIFEST")/$(basename "$ipath")" 2>/dev/null || printf '(없음)\n'
  printf '\n## design document\n\n'
  cat "$DOC" 2>/dev/null || printf '(없음)\n'
}

rekick_s0_unusable() {
  # rekick_s0_unusable <why> — the run-scope park of an input or answer S0
  # cannot use. Always returns 1.
  park "S0" run 무효화 "게이트 park" "P0 잔존 후속 런의 첫 단계가 쓸 수 없는 입력이다 — $1"
  return 1
}

s0_arm() {
  # Returns 0 when the run goes on to the design arm, 1 when it was parked.
  [ "$(manifest_provenance_field '원인' 2>/dev/null)" = "P0잔존" ] || return 0
  local pred pled pman sel row branch why insha dest rep sid
  pred=$(manifest_provenance_field '이어받은 런')
  pled="$(dirname "$MANIFEST")/$pred.md"
  pman="$(dirname "$MANIFEST")/$pred.plan.md"
  run_gate_call gate_chain_verify "$pled" "$pred" >/dev/null 2>&1 \
    || { rekick_s0_unusable "앞 런 $pred 의 원장이 사슬 검증을 지나지 않는다 ($pled)"; return 1; }
  sel=$(run_gate_call gate_rekick_p0_residual "$pled" "$pman" 2>/dev/null) \
    || { rekick_s0_unusable "앞 런 $pred 의 원장에서 확인 리뷰 상한의 P0 잔존 세그먼트를 찾지 못했다"; return 1; }
  while IFS='	' read -r sid rep; do
    [ -n "$sid" ] || continue
    [ -f "$rep" ] || { rekick_s0_unusable "세그먼트 $sid 의 상한 리포트가 없다: ${rep:-(없음)}"; return 1; }
  done <<EOF
$sel
EOF
  printf '%s\n' "$sel" > "$RUN_DIR/rekick-p0.tsv"

  row=$(rekick_branch_row)
  if [ -n "$row" ]; then
    branch=$(manifest_row_fields "$row" '갈래')
    log "S0 — 이 런의 갈래 선택 행이 이미 있다(갈래 $branch) — 판단을 다시 부르지 않는다"
  elif why=$(rekick_redesign_allowed); then
    local input env out_json
    input="$RUN_DIR/rekick-branch.input.md"
    rekick_branch_input "$sel" "$pled" > "$input"
    insha=$(shasum -a 256 "$input" | cut -d' ' -f1)
    if [ "$(wc -c < "$input" | tr -d ' ')" -gt "$REKICK_BRANCH_INPUT_MAX" ]; then
      rekick_s0_unusable "판단 입력이 상한 ${REKICK_BRANCH_INPUT_MAX} 바이트를 넘는다 ($(wc -c < "$input" | tr -d ' ') 바이트)"
      return 1
    fi
    env="$RUN_DIR/log/rekick-branch.envelope.json"
    mkdir -p "$RUN_DIR/log"
    judgment_call rekick-branch "$input" "$env" >/dev/null \
      || { rekick_s0_unusable "갈래 판단 호출이 쓸 수 있는 답을 내지 못했다"; return 1; }
    out_json="$RUN_DIR/rekick-branch.json"
    judgment_result "$env" > "$out_json" 2>/dev/null \
      || { rekick_s0_unusable "갈래 판단 답을 읽지 못했다"; return 1; }
    branch=$(jq -r '.branch // empty' "$out_json" 2>/dev/null || true)
    why=$(jq -r '.rationale // empty' "$out_json" 2>/dev/null || true)
    case "$branch" in
      재수렴|재설계) : ;;
      사람) park "S0" run 무효화 "게이트 park" "갈래 판단이 사람을 골랐다 — ${why:-근거 없음}"; return 1 ;;
      *) rekick_s0_unusable "갈래 판단 답이 닫힌 값 밖이다: ${branch:-(없음)}"; return 1 ;;
    esac
    case "$branch" in
      재수렴) dest="$(printf '%s\n' "$sel" | cut -f1 | awk 'NF { printf "%sS0R:%s:reconverge", (n++ ? ", " : ""), $0 }')" ;;
      재설계) dest="$RUN_DIR/prior-design/ · $RUN_DIR/prior-audit/" ;;
    esac
    ledger_row '자율 승인' "kind=rekick-branch" "갈래=$branch" "근거=${why:-근거 없음}" \
      "입력 sha256=$insha" "목적지=$dest"
  else
    branch=재수렴
    dest="$(printf '%s\n' "$sel" | cut -f1 | awk 'NF { printf "%sS0R:%s:reconverge", (n++ ? ", " : ""), $0 }')"
    ledger_row '자율 승인' "kind=rekick-branch" "갈래=재수렴" "근거=재설계가 허용되지 않아 판단 없이 재수렴한다 — $why" \
      "입력 sha256=-" "목적지=$dest"
  fi

  case "$branch" in
    재수렴) s0_reconverge "$sel" ;;
    재설계) s0_redesign_prepare ;;
    *) rekick_s0_unusable "선택 행의 갈래를 읽지 못했다: ${branch:-(없음)}" ;;
  esac
}

s0_reconverge() {
  # s0_reconverge <selector output> — one re-convergence per P0 segment, in
  # ledger order. The stage id is `S0R:<segment>:reconverge`: the same on a
  # resumed run, so a re-convergence that already ended normally is known by
  # its row, and the same in every link, so a `결함` ending it causes carries
  # the same fingerprint a second time and the chain stops on it.
  local sel="$1" seg rep sid prior pclass src rclass
  while IFS='	' read -r seg rep; do
    [ -n "$seg" ] || continue
    sid="S0R:$seg:reconverge"
    prior=$( { run_section_rows 'stage-result' || true; } | { grep -F "| 파견 id=$sid |" || true; } | tail -1)
    if [ -n "$prior" ]; then
      pclass=$(manifest_row_fields "$prior" '종단 부류')
      if [ "$pclass" = "정상 완료" ]; then
        log "S0 — $sid 는 이 런에서 이미 정상 종단했다 — 다시 띄우지 않는다"
        continue
      fi
      RUN_END_HALT_STAGE="$sid"
      park "$sid" run 무효화 "게이트 park" \
        "이 런의 S0 재수렴이 이미 종단 부류 ${pclass:-미상} 로 끝났다 — 다시 띄우지 않는다" \
        "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "$sid")" 2>/dev/null)"
      return 1
    fi
    src=0
    CC_SPAWN_PARK_TARGET="$sid" stage_spawn "$sid" "$(alias_root "$(home_alias)")" \
      "/cc-cmds:design-reconverge $(doc_arg) \"상한 P0 잔여 $rep\"" || src=$?
    if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
      park_router "$sid" "$sid" run; return 1
    fi
    [ "$src" = "0" ] || (exit "$src")
    stage_wait_all "$sid"
    spawn_lineage_release "$sid"
    if predicate_reconverge "$sid"; then
      rclass=$(classify_termination "$sid" "$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')" 0)
    else
      rclass=$(classify_termination "$sid" "$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')" 1)
      [ "$rclass" != "정상 완료" ] || rclass='공허한 성공'
    fi
    reconverge_row "$seg" "$sid" "$rclass"
    if [ "$rclass" != "정상 완료" ]; then
      # Parked, not passed over as the loop's re-convergence is: the run's end
      # classification reads RUN_END_HALT_STAGE, and a halt this stage wrote
      # must reach it to end the run under its own cause.
      RUN_END_HALT_STAGE="$sid"
      park "$sid" run 무효화 "게이트 park" "S0 재수렴이 종단 부류 $rclass 로 끝났다" \
        "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "$sid")" 2>/dev/null)"
      return 1
    fi
    report_append "재수렴" "S0 — $seg 의 상한 P0 잔여로 문서를 다시 수렴했다 ($sid)"
  done <<EOF
$sel
EOF
  return 0
}

s0_redesign_prepare() {
  # Copy the interview record under this run's id, then move the document and
  # its audit reports aside, so the design arm designs and the audit audits.
  # Each step is skipped when its result is already there.
  local irow ipath isha src dst cur f name pd pa
  irow=$(manifest_interview_row)
  ipath=$(manifest_row_fields "$irow" '인터뷰 기록')
  isha=$(manifest_row_fields "$irow" 'sha256')
  src="$(dirname "$MANIFEST")/$(basename "$ipath")"
  dst="$(dirname "$MANIFEST")/$RUN_ID.interview.md"
  cur=$( { shasum -a 256 "$dst" 2>/dev/null || true; } | cut -d' ' -f1)
  if [ "$cur" != "$isha" ]; then
    [ -f "$src" ] || { rekick_s0_unusable "인터뷰 기록이 없다: $src"; return 1; }
    cur=$(shasum -a 256 "$src" | cut -d' ' -f1)
    [ "$cur" = "$isha" ] || { rekick_s0_unusable "인터뷰 기록의 sha256 이 매니페스트 행과 다르다 ($src)"; return 1; }
    cp "$src" "$dst.tmp.$$" && mv "$dst.tmp.$$" "$dst" \
      || { rm -f "$dst.tmp.$$"; rekick_s0_unusable "인터뷰 기록을 이 런 id 로 복사하지 못했다: $dst"; return 1; }
  fi
  pd="$RUN_DIR/prior-design"; pa="$RUN_DIR/prior-audit"
  mkdir -p "$pd" "$pa"
  name=$(basename "$DOC")
  if [ ! -f "$pd/$name" ]; then
    [ -f "$DOC" ] || { rekick_s0_unusable "옮길 설계 문서가 없다: $DOC"; return 1; }
    mv "$DOC" "$pd/$name" || { rekick_s0_unusable "설계 문서를 옮기지 못했다: $DOC"; return 1; }
  fi
  # The marker, not the moved files, says the move was done: a document never
  # audited leaves nothing in the directory, and a resumed run would otherwise
  # move the new design's own audit reports aside.
  if [ -n "$DOC_SLUG" ] && [ ! -f "$pa/.moved" ]; then
    for f in "$DOC_BASE/docs/design-audit/$DOC_SLUG.md" "$DOC_BASE/docs/design-audit/$DOC_SLUG".reader-*.md; do
      [ -f "$f" ] || continue
      mv "$f" "$pa/" || { rekick_s0_unusable "감사 리포트를 옮기지 못했다: $f"; return 1; }
    done
    : > "$pa/.moved"
  fi
  report_append "재설계" "S0 — 앞 문서를 $pd 로, 감사 리포트를 $pa 로 옮기고 인터뷰 기록을 이 런 id 로 복사했다"
  return 0
}

rekick_redesign_input() {
  # The `재설계 입력:` operands — the set-aside document, the judgment's answer
  # and each cap report — when this run chose to redesign; nothing otherwise.
  local row sel out
  row=$(rekick_branch_row)
  [ -n "$row" ] && [ "$(manifest_row_fields "$row" '갈래')" = "재설계" ] || return 1
  sel=$(cut -f2 "$RUN_DIR/rekick-p0.tsv" 2>/dev/null | awk 'NF' | tr '\n' ' ')
  out="$RUN_DIR/prior-design/$(basename "$DOC") $RUN_DIR/rekick-branch.json ${sel% }"
  printf '%s' "${out% }"
}

design_stage_cmd() {
  # design_stage_cmd <skill> — the design stage's command, for its first
  # dispatch and for every re-dispatch alike, so a redesign's input reaches
  # each of them.
  local cmd ri
  cmd="/cc-cmds:$1 $DOC \"$(manifest_intent_line)\""
  if ri=$(rekick_redesign_input); then
    cmd="$cmd \"재설계 입력: $ri\""
  fi
  printf '%s' "$cmd"
}

# ---------------------------------------------------------------------------
# S1 DESIGN — headless, one pass, BEFORE the audit: the audit reads a frozen
# document and this is the stage that writes and freezes one. Returns 0 when the
# run goes on to the audit and 1 when it was parked here.
#
# IT FIRES ONLY ON AN ABSENT DOCUMENT. The earlier condition was "the document
# lacks the stage's freeze line", which is the negation of an artifact
# predicate and not a statement about who wrote the document — every document a
# person wrote before the run lacks that line, so the arm aimed at them, and a
# stage that saves over its target would have saved over theirs. A document
# that exists is not this run's to design, whatever it contains; it is recorded
# as an autonomous decision and handed to the audit as it stands.
#
# A RESUMED RUN IS JUDGED BY ITS OWN LEDGER. A `stage-result` row for this stage
# in this run means it was dispatched already, and it is not dispatched again:
# a completed stage froze the document, and one that halted or died left a
# document partway through its walkthrough, which neither a second design nor
# the audit may take. The row is the evidence because the driver already
# writes it — marking the document instead would add a write form to the stage.
#
# Two guards, then, and the freeze line is neither of them.
# ---------------------------------------------------------------------------
design_arm() {
  [ "$(manifest_plan_field '.design_required')" = "true" ] || return 0

  # NO DOCUMENT PATH, NO DESIGN. The stage takes the document path as its first
  # positional argument and writes there; a manifest that requires a design but
  # declares no document gives it nowhere to land. Skipping is recorded as an
  # autonomous decision, same shape as the audit skip, so the morning sees that
  # the graph asked for a stage the run could not place.
  if [ -z "$DOC" ]; then
    log "S1 설계 건너뜀 — 설계가 필요하다고 선언됐으나 이 런에는 설계 문서 경로가 없다 (앵커 종류 $ANCHOR_KIND)"
    ledger_row '자율 승인' "kind=design-composition" "결정=설계 스테이지를 띄우지 않는다" \
      "기각된 대안=빈 문서 인자로 설계를 띄운다" "등급=1" \
      "기준=이 런의 매니페스트가 설계 문서 경로를 선언하지 않아 스테이지가 쓸 자리가 없다" \
      "되돌리는 법=매니페스트에 설계 문서를 적고 런을 다시 킥오프한다" \
      "근거=design_required=true · 앵커 종류 $ANCHOR_KIND · 앵커 키 $ANCHOR_KEY"
    return 0
  fi

  local prior prior_class
  prior=$(run_section_rows 'stage-result' | { grep -F '스테이지=S1design ' || true; } | tail -1)
  if [ -n "$prior" ]; then
    prior_class=$(printf '%s' "$prior" | tr '|' '\n' | sed -n 's/^ *종단 부류=//p' | sed 's/[[:space:]]*$//' | tail -1)
    if [ "$prior_class" = "정상 완료" ]; then
      log "S1 설계 건너뜀 — 이 런의 설계 스테이지가 이미 완주했다 ($DOC_KEY)"
      return 0
    fi
    # A CRASH THAT SAVED NOTHING IS DISPATCHED AGAIN. A transient API usage limit
    # is filed `한도 종료` when the stage's own stream shows it and `크래시`
    # otherwise, and both are read here as `크래시`: parking on either ends the
    # run for a cause that may clear by itself. The document decides instead:
    # nothing at the path, or the spawn-time stub, means the crash carried
    # nothing off.
    # A HOLLOW SUCCESS IS THE SAME SHAPE FROM THE OTHER SIDE. The stage exited 0
    # and the artifact predicate said no document — a team member that ended its
    # turn with no witness left, a save that never happened before the turn
    # boundary, a background-wait ceiling reached mid-discussion. Nothing about
    # those is more permanent than a crash, and the test is identical: the
    # document decides, so a retry that would overwrite saved work is still
    # refused and one that would overwrite nothing is allowed.
    if { [ "$(terminal_route_class "$prior_class")" = "크래시" ] || [ "$prior_class" = "공허한 성공" ]; } \
       && { [ ! -e "$DOC" ] || doc_is_early_stub "$DOC"; }; then
      log "S1 설계 재파견 — 앞선 시도가 $prior_class 로 끝났고 저장된 문서가 없다 ($DOC_KEY)"
    else
      park "S1design" run 무효화 "게이트 park" \
        "이 런의 설계 스테이지가 이미 종단 부류 ${prior_class:-미상} 로 끝났다 — 다시 설계하지도 감사로 넘기지도 않는다" \
        "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "S1design")" 2>/dev/null)"
      return 1
    fi
  fi

  # THE ONE FILE THIS BRANCH LETS THROUGH IS THE STAGE'S OWN SPAWN-TIME STUB.
  # Existence alone read that stub as a finished design, so a stage that died
  # after spawning left behind the very file that stopped it being dispatched
  # again. Everything else at the path — a person's document, a completed
  # dispatch's, a hand dispatch's — still stops the arm exactly as before.
  if [ -e "$DOC" ] && ! doc_is_early_stub "$DOC"; then
    log "S1 설계 건너뜀 — 설계 문서가 이미 있다 ($DOC_KEY)"
    ledger_row '자율 승인' "kind=design-composition" "결정=설계 스테이지를 띄우지 않는다" \
      "기각된 대안=있는 문서 위로 설계를 띄운다" "등급=1" \
      "기준=문서가 이미 있다" \
      "되돌리는 법=문서를 지우고 런을 다시 킥오프한다" \
      "근거=design_required=true · $DOC_KEY · 동결 줄 $(doc_is_frozen "$DOC" && printf '있음' || printf '없음')"
    return 0
  fi

  # THE SKILL FILE IS CHECKED BEFORE THE DISPATCH. The gate verifies nothing
  # about a skill's existence, and whether the CLI fails loudly on an unknown
  # slash command has not been observed — so a misspelled arm here would be a
  # stage that ran, billed, produced nothing and was classified a hollow
  # success. A missing file is a park, not a dispatch; that is the whole cost
  # of the check, and it does not depend on the observation.
  # THE SKILL IS READ FROM THE FROZEN PLAN, NOT CHOSEN HERE. `manifest_design_skill`
  # is the one place that maps scope and tier to a skill — a base run designs
  # with the base skill, a `solo` run with the lead-only skill, and every other
  # plan, including one frozen before either field existed, with the discussion
  # skill.
  local plugin_dir1 skill_file1 skill1
  skill1=$(manifest_design_skill)
  plugin_dir1=$(cd "$ORCH_DIR/.." && pwd)
  skill_file1="$plugin_dir1/skills/$skill1/SKILL.md"
  if [ ! -f "$skill_file1" ]; then
    park "S1design" run 막힘 "스킬 파일 부재" "$skill_file1 가 없다 — 존재하지 않는 스킬로 디스패치하지 않는다"
    return 1
  fi
  # Home alias root, document path first, task sentence second — the same
  # shape as the reconverge arm: a design stage has no segment worktree and
  # writes only the document, so the alias root is the right cwd. The stage
  # id contains `design` and neither `audit` nor `reconverge`, which is what
  # selects the `design` settings variant in `stage_spawn`.
  local src1=0
  dispatch_stage S1design "$(alias_root "$(home_alias)")" \
    "$(design_stage_cmd "$skill1")" || src1=$?
  if [ "$src1" = "$STAGE_SPAWN_PARK_RC" ]; then
    park_router "S1design" "S1design" run
    return 1
  fi
  [ "$src1" = "0" ] || (exit "$src1")
  local rc1 pred1 class1 acct1
  rc1=$(cat "$RUN_DIR/S1design.rc" 2>/dev/null || printf '1')
  if predicate_design S1design; then pred1=0; else pred1=1; fi
  class1=$(classify_termination S1design "$rc1" "$pred1")
  acct1=$(stage_account_of S1design)
  local om1 ro1 re1
  om1=$(stage_org_moves_of S1design); ro1=$(stage_reattach_org_of S1design); re1=$(stage_reattach_ctx_of S1design)
  ledger_row 'stage-result' "세그먼트=-" "스테이지=S1design" "파견 id=S1design" "종료 코드=$rc1" \
    "아티팩트 술어 결과=$pred1" "실행 버전=$(stage_attempt_pinned S1design)" \
    "세션 id=$(stage_session_id "S1design")" "부모=$(stage_parent_id)" \
    "압축 창=$(stage_window_of S1design)" "레인=$(stage_lane_of S1design)" ${acct1:+"계정=$acct1"} \
    ${om1:+"조직 이동=$om1"} ${ro1:+"재부착 조직=$ro1"} ${re1:+"재기록 추정=$re1"} "기록자=드라이버" \
    "effort=$(stage_effort_rec_of S1design)" "서빙 모델=$(stage_served_model_of "$(stage_log_path S1design)")" \
    "종단 부류=$class1" "실패 서명=$(row_signature S1design design "$class1" - -)"
  absorb_stage_judgment S1design S1design "$(home_alias)"
  # The absorber above keys on the stage, not on the run-scope `-`: a `-` key is
  # every run-scope stage's at once, and the open-judgment check could not tell
  # this stage's question from another's.
  # The design row carries no `종류`, so the `토론 패스` row is placed by the
  # stage id rather than by the kind the gate's recorder reads.
  run_gate_call gate_record_discussion_passes S1design "$(stage_attempt_pinned S1design)" || true
  # An unfrozen document does not go on to the audit or the segment plan —
  # both read the freeze as a precondition.
  case "$class1" in
    '정상 완료') report_append "설계" "문서 동결 — $DOC_KEY" ;;
    '의도된 park') RUN_END_HALT_STAGE=S1design; park "S1design" run 무효화 "게이트 park" "중단 기록 존재" "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "S1design")" 2>/dev/null)"; return 1 ;;
    '공허한 성공')
      if continue_or_park S1design S1design - S1design "$(alias_root "$(home_alias)")" \
           "$(design_stage_cmd "$skill1")" \
           "동결된 설계 문서도 정지 기록도 없다" "$(home_alias)" -- predicate_design; then
        report_append "설계" "문서 동결 — $DOC_KEY"
      else
        [ "$CONTINUE_CLASS" != "라우터 판정" ] || { park_router "S1design" "S1design" run "$CONTINUE_PARK_REASON"; return 1; }
        [ -z "$CONTINUE_BLOCKED" ] || { park "S1design" run 막힘 "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
        park "S1design" run 무효화 "게이트 park" "$CONTINUE_PARK_REASON" "${CONTINUE_PARK_RECALL:-(없음)}"; return 1
      fi ;;
    # A refused design stage is NOT in the crash redispatch window above: a fresh
    # dispatch would design again over the document it had already saved. It
    # gets one re-attachment of its own session, then a park under `거절 소진`.
    '거절 종료')
      if refusal_or_park S1design S1design - S1design "$(alias_root "$(home_alias)")" \
           "$(design_stage_cmd "$skill1")" \
           "동결된 설계 문서도 정지 기록도 없다" "$(home_alias)" -- predicate_design; then
        report_append "설계" "문서 동결 — $DOC_KEY"
      else
        [ "$CONTINUE_CLASS" != "라우터 판정" ] || { park_router "S1design" "S1design" run "$CONTINUE_PARK_REASON"; return 1; }
        [ -z "$CONTINUE_REFUSED" ] || { park "S1design" run "거절 소진" "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
        [ -z "$CONTINUE_BLOCKED" ] || { park "S1design" run 막힘 "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
        park "S1design" run 무효화 "게이트 park" "$CONTINUE_PARK_REASON" "${CONTINUE_PARK_RECALL:-(없음)}"; return 1
      fi ;;
    *) park "S1design" run 무효화 "게이트 park" "종단 부류 $class1"; return 1 ;;
  esac
  spawn_lineage_release S1design
  return 0
}

# ---------------------------------------------------------------------------
# S2split — the base run's split stage. It re-checks the audited document and
# publishes its tickets as the frozen `베이스 발행` row says, or records them as
# document-only, and leaves the registry beside the document. The row's
# `종류=split` is what tells it apart from the audit's driver row, which carries
# no kind.
#
# IT TAKES THE ROUTER'S PRECONDITIONS. The gate refuses a router's split until
# the audit step's last row is `정상 완료` and the document is frozen, but this
# arm dispatches through `stage_spawn` and never reaches that check, so it asks
# the same two questions itself. The tracker writes a split makes cannot be
# undone, so a document no audit of this run has read is not published.
#
# A RESUMED RUN IS JUDGED BY ITS OWN LEDGER, as the design arm is: a split that
# finished and whose registry still matches the document is not dispatched
# again, and one that stopped on purpose — a halt record, or a question it would
# not answer for a person — is parked again without a dispatch, because a second
# attempt asks the same question and bills for it.
#
# A SPLIT THAT CARRIED NOTHING OFF GETS ONE FRESH ATTEMPT. A crash, a usage-limit
# end and a hollow success leave the registry partway at worst, and
# `base-split.py` resumes from the registry, so a fresh dispatch neither repeats
# a write nor skips one. One retry, then a park, as the design arm does.
# ---------------------------------------------------------------------------
split_retryable() {
  case "$(terminal_route_class "${1:-}")" in
    '크래시'|'한도-형상 회수'|'공허한 성공') return 0 ;;
  esac
  return 1
}

split_arm() {
  local plugin_dir skill_file cmd src rc pred class acct prior prior_class audit_last try=1
  plugin_dir=$(cd "$ORCH_DIR/.." && pwd)
  skill_file="$plugin_dir/skills/design-base-unattended/SKILL.md"
  if [ ! -f "$skill_file" ]; then
    park "S2split" run 막힘 "스킬 파일 부재" "$skill_file 가 없다 — 존재하지 않는 스킬로 디스패치하지 않는다"
    return 1
  fi

  prior=$(run_section_rows 'stage-result' | { grep -F '| 스테이지=S2split |' || true; } | tail -1)
  if [ -n "$prior" ]; then
    prior_class=$(printf '%s' "$prior" | tr '|' '\n' | sed -n 's/^ *종단 부류=//p' | sed 's/[[:space:]]*$//' | tail -1)
    if [ "$prior_class" = "정상 완료" ] && split_registry_complete "$DOC"; then
      log "S2split 건너뜀 — 이 런의 분할이 이미 완주했고 등록부가 지금 문서와 맞는다 ($DOC_KEY)"
      return 0
    fi
    if ! split_retryable "$prior_class"; then
      park "S2split" run 무효화 "게이트 park" \
        "이 런의 분할이 이미 종단 부류 ${prior_class:-미상} 로 끝났다 — 다시 파견하지 않는다" \
        "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "S2split")" 2>/dev/null)"
      return 1
    fi
    log "S2split 재파견 — 앞선 시도가 $prior_class 로 끝났다 ($DOC_KEY)"
  fi

  audit_last=$(run_section_rows 'stage-result' | { grep -F '| 스테이지=S2 |' || true; } | tail -1 \
    | tr '|' '\n' | sed -n 's/^ *종단 부류=//p' | sed 's/[[:space:]]*$//' | tail -1)
  if [ "$audit_last" != "정상 완료" ]; then
    park "S2split" run 무효화 "게이트 park" \
      "이 런의 감사가 정상 완료로 끝나지 않았다 (${audit_last:-행 없음}) — 감사가 읽지 않은 문서로 분할하지 않는다"
    return 1
  fi
  if ! doc_is_frozen "$DOC"; then
    park "S2split" run 무효화 "게이트 park" "설계 문서가 동결돼 있지 않다 — 동결되지 않은 문서로 분할하지 않는다"
    return 1
  fi

  cmd="/cc-cmds:design-base-unattended --split $DOC"
  while :; do
    src=0
    rm -f "$RUN_DIR/S2split.rc"
    dispatch_stage S2split "$(alias_root "$(home_alias)")" "$cmd" || src=$?
    if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
      park "S2split" run 막힘 "게이트 park" "$STAGE_SPAWN_PARK_REASON"
      return 1
    fi
    [ "$src" = "0" ] || (exit "$src")
    rc=$(cat "$RUN_DIR/S2split.rc" 2>/dev/null || printf '1')
    if predicate_split S2split; then pred=0; else pred=1; fi
    class=$(classify_termination S2split "$rc" "$pred")
    acct=$(stage_account_of S2split)
    local om ro re
    om=$(stage_org_moves_of S2split); ro=$(stage_reattach_org_of S2split); re=$(stage_reattach_ctx_of S2split)
    ledger_row 'stage-result' "세그먼트=-" "스테이지=S2split" "파견 id=S2split" "종류=split" "종료 코드=$rc" \
      "아티팩트 술어 결과=$pred" "실행 버전=$(stage_attempt_pinned S2split)" \
      "세션 id=$(stage_session_id "S2split")" "부모=$(stage_parent_id)" \
      "압축 창=$(stage_window_of S2split)" "레인=$(stage_lane_of S2split)" ${acct:+"계정=$acct"} \
      ${om:+"조직 이동=$om"} ${ro:+"재부착 조직=$ro"} ${re:+"재기록 추정=$re"} "기록자=드라이버" \
      "effort=$(stage_effort_rec_of S2split)" "서빙 모델=$(stage_served_model_of "$(stage_log_path S2split)")" \
      "종단 부류=$class" "실패 서명=$(row_signature S2split split "$class" - -)"
    absorb_stage_judgment S2split S2split "$(home_alias)"
    if [ "$pred" = "0" ] && [ "$class" = "정상 완료" ]; then
      report_append "분할" "베이스 분할 완료 — $(split_registry_path "$DOC")"
      spawn_lineage_release S2split
      return 0
    fi
    if [ "$try" = "1" ] && split_retryable "$class" && ! stage_open_judgment S2split; then
      log "S2split: $class — 등록부에서 이어 가는 새 시도 1회"
      try=2
      continue
    fi
    break
  done
  case "$class" in
    '의도된 park')
      RUN_END_HALT_STAGE=S2split
      park "S2split" run 무효화 "게이트 park" "중단 기록 존재" "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "S2split")" 2>/dev/null)" ;;
    *)
      if [ "$try" = "2" ]; then
        park "S2split" run 무효화 "게이트 park" "재시도 소진 — 새 시도도 분할 술어 불성립, 종단 부류 $class"
      else
        park "S2split" run 무효화 "게이트 park" "분할 술어 불성립 — 종단 부류 $class"
      fi ;;
  esac
  return 1
}

# ---------------------------------------------------------------------------
# S2V — the run-scope visual stage, and the screen slices that wait on it.
#
# THE NIGHT'S SCREENS ARE GENERATED AFTER THE AUDIT AND BEFORE THE PLAN. The
# stage is the plan's single `visual` step; the manifest check already refused
# a plan with more than one, or with one placed anywhere else. It builds no
# segment, so its row carries `세그먼트=-`, and its predicate is the terminal
# literal together with the document's visual sidecar at `검토 통과`.
#
# A VISUAL STAGE THAT DID NOT FINISH HOLDS ONLY THE SCREEN SLICES. Nothing here
# parks the run: what a screen slice needs is a person's implementation
# approval at the fixed seat, and the walk asks that predicate of every screen
# slice whether the stage finished or not. A slice that touches no screen is
# planned and dispatched as if the step were not there.
#
# THE DRIVER HAS NO JUDGMENT PATH, SO IT RAISES NO QUESTION. A screen slice
# whose approval does not hold is parked before its branch or worktree is cut,
# with `재킥 원인=시각승인대기`; its followers park on the dependency guard. The
# run then ends as usual, and the morning's carry is a new kickoff of the same
# document.
# ---------------------------------------------------------------------------
manifest_has_visual_step() {
  [ -n "${MANIFEST:-}" ] || return 1
  [ "$(manifest_plan_json 2>/dev/null \
        | jq -r '[.steps[]? | select(type == "object" and .skill == "visual")] | length' 2>/dev/null \
        || true)" = "1" ]
}

slice_is_screen() {
  # slice_is_screen <doc> <slice id> — a slice whose `**화면**` lists screen
  # ids, or one that carries no `**화면**` while the plan has a visual step or
  # the document has a visual sidecar: a slice that does not say waits for
  # every screen. `없음` never waits.
  local v sc
  v=$(slice_field "$1" "$2" '화면')
  case "$v" in
    없음) return 1 ;;
    '')
      manifest_has_visual_step && return 0
      sc=$(visual_sidecar_path "$1" 2>/dev/null) || return 1
      [ -f "$sc" ] ;;
    *) return 0 ;;
  esac
}

# ---------------------------------------------------------------------------
# The visual publish stage (`S2P`, kind `visual-publish`). It runs after the
# visual stage, publishes the screens at the pinned lane and halts on the
# questions only a person answers. Its five halt sites are named by the step
# prefix of the record, each with the classification the record carries: one
# `<prefix> <분류>` per line. A step matches a prefix when it equals it or
# starts with `<prefix> — `.
#
# THE GATE SOURCES THIS FILE, so the table and the readers below are the one
# copy both the gate's approval predicate and the driver's park reason use.
# ---------------------------------------------------------------------------
readonly VISUAL_PUBLISH_HALT_STEPS='전제-불일치 precondition-failed
발행-실패 precondition-failed
시각-판정 gate-unanswerable
금지-후보 gate-unanswerable
디자인-시스템-판정 gate-unanswerable'

manifest_has_visual_publish_step() {
  [ -n "${MANIFEST:-}" ] || return 1
  [ "$(manifest_plan_json 2>/dev/null \
        | jq -r '[.steps[]? | select(type == "object" and .skill == "visual-publish")] | length' 2>/dev/null \
        || true)" = "1" ]
}

halt_step_has_prefix() {
  # halt_step_has_prefix <halt record> <prefix> — the record's first
  # `**스텝**` value is the prefix, or starts with `<prefix> — `.
  local step
  [ -f "$1" ] || return 1
  step=$(sed -n 's/^\*\*스텝\*\*: //p' "$1" 2>/dev/null | sed -n 1p | sed 's/[[:space:]]*$//')
  [ "$step" = "$2" ] && return 0
  case "$step" in "$2 — "*) return 0 ;; esac
  return 1
}

halt_step_is_visual_publish_site() {
  # halt_step_is_visual_publish_site <halt record> <prefix>... — the record's
  # step has one of the given prefixes, each of which is a site of the table.
  local rec="$1" p site rest
  shift
  for p in "$@"; do
    while IFS=' ' read -r site rest; do
      [ "$site" = "$p" ] || continue
      halt_step_has_prefix "$rec" "$p" && return 0
    done <<EOF
$VISUAL_PUBLISH_HALT_STEPS
EOF
  done
  return 1
}

visual_publish_latest_record() {
  # visual_publish_latest_record <prefix> — prints the path of the run's latest
  # record of one publish stage site: among `S2P#<n>.md` under the run's
  # `halt/`, the one whose step has that prefix and whose attempt number is
  # largest. 1 when there is none.
  local f b n best='' bestn=-1
  [ -n "${RUN_DIR:-}" ] && [ -d "$RUN_DIR/halt" ] || return 1
  for f in "$RUN_DIR"/halt/S2P#*.md; do
    [ -f "$f" ] || continue
    b=${f##*/}; n=${b#S2P#}; n=${n%.md}
    case "$n" in ''|*[!0-9]*) continue ;; esac
    halt_step_has_prefix "$f" "$1" || continue
    if [ "$((10#$n))" -gt "$bestn" ]; then bestn=$((10#$n)); best=$f; fi
  done
  [ -n "$best" ] || return 1
  printf '%s' "$best"
}

visual_publish_latest_verdict_record() {
  # visual_publish_latest_verdict_record — the run's latest `시각-판정` record
  # (`visual_publish_latest_record`). Only that site: the screen approval
  # names it, and a `디자인-시스템-판정` record is never a screen verdict.
  visual_publish_latest_record '시각-판정'
}

visual_ds_confirm_provenance() {
  # visual_ds_confirm_provenance <document path> — 0 when the person's
  # approval on the confirmation line stands in this run, as
  # `visual_approval_provenance` reads the screen approval: the line's `런`
  # value is this run's id; its `사람 답 <file>` names this run's latest
  # `디자인-시스템-판정` record of `S2P`; a person's last answer to that record
  # is `승인`; no refusal a person gave at the stage stands
  # (`visual_publish_standing_refusal`); and the record's
  # `제시 tokens.css=<hex>` piece is the line's `tokens.css sha256`, the palette
  # the person was shown. The latest record and its answer come from
  # `visual-check.sh run-state` (`visual_run_state`), the reader both visual
  # stages use. A line written by hand names no such record and stands
  # nowhere. Prints the reason on 1. The driver's publish predicate and the
  # gate's re-dispatch rule both read it.
  local sc base sys line src rec rid latest ans tok shown ref
  sc=$(visual_sidecar_path "$1") || { printf '확인 출처 없음 — 설계 문서의 베이스를 풀 수 없다'; return 1; }
  base=${sc%/docs/visual/*}
  sys="$base/docs/visual-system/system.md"
  line=$(grep -E '^\*\*확인\*\*: 사람 승인 — ' "$sys" 2>/dev/null | sed -n 1p)
  src=$(printf '%s\n' "$line" | sed -nE 's/^.* — 사람 답 ([A-Za-z0-9._#-]+\.md) — 런 .*$/\1/p')
  if [ -z "$src" ]; then
    printf '확인 출처 없음 — system.md 의 확인 줄에 사람 답 기록 이름이 없다'
    return 1
  fi
  case "$src" in S2P#*.md) ;; *)
    printf '확인 출처 없음 — 확인 줄의 사람 답 %s 가 S2P 의 중단 기록이 아니다' "$src"
    return 1 ;;
  esac
  rid=$(printf '%s\n' "$line" | sed -nE 's/^.* — 런 ([^[:space:]]+) — [0-9TZ:-]+[[:space:]]*$/\1/p')
  if [ -z "${RUN_ID:-}" ] || [ "$rid" != "${RUN_ID:-}" ]; then
    printf '확인 출처 없음 — 확인 줄의 런 %s 가 이 런(%s)이 아니다' "${rid:-(없음)}" "${RUN_ID:-(없음)}"
    return 1
  fi
  rec="${RUN_DIR:-}/halt/$src"
  if [ -z "${RUN_DIR:-}" ] || ! halt_step_has_prefix "$rec" '디자인-시스템-판정'; then
    printf '확인 출처 없음 — 확인 줄의 사람 답 %s 가 이 런의 디자인-시스템-판정 기록이 아니다' "$src"
    return 1
  fi
  latest=$(visual_run_state_field "$1" '디자인-시스템-판정 기록' || true)
  if [ "$latest" != "$src" ]; then
    printf '확인 출처 없음 — 확인 줄의 사람 답 %s 가 가장 마지막 디자인-시스템-판정 기록 %s 이 아니다' "$src" "${latest:-(없음)}"
    return 1
  fi
  ans=$(visual_run_state_field "$1" '디자인-시스템-판정 사람 답' || true)
  if [ "$ans" != '승인' ]; then
    printf '확인 출처 없음 — 디자인-시스템-판정 기록 %s 에 대한 사람의 마지막 답이 「승인」 이 아니다 (%s)' "$src" "${ans:-없음}"
    return 1
  fi
  if ref=$(visual_publish_standing_refusal); then
    ref=${ref#*$'\t'}
    printf '확인 출처 없음 — 시각 발행 단계 중단 기록 %s 에 사람이 남긴 「%s」 답이 서 있다' "$(basename "${ref%%$'\t'*}")" "${ref#*$'\t'}"
    return 1
  fi
  tok=$(printf '%s\n' "$line" | sed -nE 's/^.* — tokens\.css sha256 ([0-9a-f]{64}) — .*$/\1/p')
  shown=$(grep -oE '제시 tokens\.css=[0-9a-f]{64}' "$rec" 2>/dev/null | tail -1 | sed 's/^제시 tokens\.css=//')
  if [ -z "$shown" ] || [ "$shown" != "$tok" ]; then
    printf '확인 출처 없음 — 디자인-시스템-판정 기록 %s 이 사람에게 보인 tokens.css(%s)가 확인 줄의 값과 다르다' "$src" "${shown:-(없음)}"
    return 1
  fi
  return 0
}

visual_publish_person_answer() {
  # visual_publish_person_answer <halt record> <option>... — prints the option
  # of the last `중단 답` row of this run that answers the record (its `중단
  # 기록` names the same file under the run's `halt/`) and was given by a
  # person, when that option is one of the options. 1 when there is none, or
  # when the person's last answer to the record chose something else: a later
  # answer replaces an earlier one, so a `승인` followed by a `거부` reads as
  # `거부`, the way `visual_publish_standing_refusal` reads the same rows.
  local rec="$1" row f by opt o hit=''
  shift
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    f=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *중단 기록=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ "${f##*/}" = "${rec##*/}" ] || continue
    by=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *답한 주체=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ "$by" = "사람" ] || continue
    opt=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *선택지=//p' | sed 's/[[:space:]]*$//' | tail -1)
    hit=''
    for o in "$@"; do
      if [ "$o" = "$opt" ]; then hit=$opt; fi
    done
  done <<EOF
$(run_section_rows '중단 답' 2>/dev/null || true)
EOF
  [ -n "$hit" ] || return 1
  printf '%s' "$hit"
}

visual_publish_standing_refusal() {
  # visual_publish_standing_refusal — the run's standing refusal from the
  # visual publish stage, as `<상태>\t<중단 기록>\t<선택지>`: the last `중단 답`
  # row a person wrote to a `시각-판정`, `디자인-시스템-판정` or `발행-실패`
  # record of `S2P`, when it chose `거부` (state `거부`) or `발행하지 않음`
  # (state `무효`). 1 when the last such answer was anything else, or there is
  # none: a later `승인` supersedes an earlier refusal. The other answers to a
  # `발행-실패`, `다시 발행` and `다른 계정으로 이동`, are such an answer: they
  # are carried back to the stage like any other answer, and only the gate's
  # launch reads the second one by name (`gate_visual_move_commit`).
  #
  # ONE READER FOR THE GATE AND THE DRIVER. The approval provenance, the publish
  # stage's artifact predicate and the gate's linked close all read the refusal
  # here, so none of them can see an approval the others see refused.
  local row f by opt rec st='' out=''
  [ -n "${RUN_DIR:-}" ] || return 1
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    f=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *중단 기록=//p' | sed 's/[[:space:]]*$//' | tail -1)
    case "${f##*/}" in S2P#*.md) ;; *) continue ;; esac
    by=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *답한 주체=//p' | sed 's/[[:space:]]*$//' | tail -1)
    [ "$by" = "사람" ] || continue
    rec="$RUN_DIR/halt/${f##*/}"
    opt=$(printf '%s' "$row" | tr '|' '\n' | sed -n 's/^ *선택지=//p' | sed 's/[[:space:]]*$//' | tail -1)
    if halt_step_has_prefix "$rec" '시각-판정' || halt_step_has_prefix "$rec" '디자인-시스템-판정'; then
      if [ "$opt" = "거부" ]; then st='거부'; out="$rec"$'\t'"$opt"; else st=''; out=''; fi
    elif halt_step_has_prefix "$rec" '발행-실패'; then
      if [ "$opt" = "발행하지 않음" ]; then st='무효'; out="$rec"$'\t'"$opt"; else st=''; out=''; fi
    fi
  done <<EOF
$(run_section_rows '중단 답' 2>/dev/null || true)
EOF
  [ -n "$st" ] || return 1
  printf '%s\t%s' "$st" "$out"
}

visual_approval_provenance() {
  # visual_approval_provenance <approval helper output> — 0 when the approval
  # line may stand in this run. A run whose plan holds the publish stage takes
  # an approval only from a person's answer: the line carries the tail naming
  # the run's latest `시각-판정` record, and a person answered that record
  # `승인`. A line with no tail does not stand there, and no line stands while
  # a person's refusal at the stage stands (`visual_publish_standing_refusal`):
  # a `거부` to a `시각-판정` or a `발행하지 않음` to a `발행-실패` given after
  # the `승인` is the person's later word. Prints the reason on 1. A run
  # without the publish stage takes the line as the helper read it.
  local src latest ref rec
  manifest_has_visual_publish_step || return 0
  if ref=$(visual_publish_standing_refusal); then
    ref=${ref#*$'\t'}; rec=${ref%%$'\t'*}
    printf '승인 무효 — 시각 발행 단계 중단 기록 %s 에 사람이 남긴 「%s」 답이 서 있다' "${rec##*/}" "${ref#*$'\t'}"
    return 1
  fi
  src=$(printf '%s\n' "$1" | sed -n 's/^출처 사람 답 //p' | sed -n 1p)
  if [ -z "$src" ]; then
    printf '승인 무효 — 이 런은 시각 발행 단계(S2P)를 두므로 구현 승인 줄은 사람 답 출처 꼬리를 달아야 한다'
    return 1
  fi
  if ! latest=$(visual_publish_latest_verdict_record); then
    printf '승인 무효 — 출처 꼬리 %s 가 가리킬 S2P 의 시각-판정 중단 기록이 이 런에 없다' "$src"
    return 1
  fi
  if [ "${latest##*/}" != "$src" ]; then
    printf '승인 무효 — 출처 꼬리 %s 가 가장 마지막 시각-판정 기록 %s 이 아니다' "$src" "${latest##*/}"
    return 1
  fi
  if ! visual_publish_person_answer "$latest" '승인' >/dev/null; then
    printf '승인 무효 — 시각-판정 기록 %s 에 사람이 「승인」 으로 답한 중단 답 행이 없다' "$src"
    return 1
  fi
  return 0
}

# The reason visual_publish_redispatch_holds prints when the approval verdict is
# not an input bundle mismatch. The gate's refusal tells it apart from the other
# conditions by this prefix.
VISUAL_REDISPATCH_NOT_BUNDLE='구현 승인 판정이 입력 묶음 불일치가 아니다'

visual_publish_redispatch_holds() {
  # visual_publish_redispatch_holds <design document> — 0 when a person's
  # approval of this run broke on its inputs, so the publish stage may run
  # again to ask the verdict over the current screens. All four hold:
  # (1) the approval helper's first line starts with
  #     `승인 무효 — 입력 묶음이 달라졌다`;
  # (2) the ` — 사람 답 <file>` tail of the sidecar's `**구현 승인**` line,
  #     read from the line itself because a void verdict prints no
  #     provenance line, names the run's latest `시각-판정` record
  #     (`visual_publish_latest_verdict_record`);
  # (3) a person's last answer to that record is `승인`
  #     (`visual_publish_person_answer`);
  # (4) no refusal a person gave at the stage stands
  #     (`visual_publish_standing_refusal`).
  # A line without the tail never holds, so `visual_approval_provenance` keeps
  # refusing the interactive phase's lines. Once the re-dispatched stage asks a
  # new `시각-판정`, the latest record changes and the same line no longer
  # holds, so the rule does not repeat. Prints the first condition that fails
  # on 1. The gate's re-dispatch rule and `visual_approval_route_hint` both
  # read it, so the hint never promises a dispatch the gate refuses.
  local pl sc line src latest ref rec
  pl=''
  [ -z "${1:-}" ] || pl=$(bash "$ORCH_DIR/visual-check.sh" approval "$1" 2>/dev/null | sed -n 1p)
  case "$pl" in
    '승인 무효 — 입력 묶음이 달라졌다'*) ;;
    *)
      printf '%s (%s)' "$VISUAL_REDISPATCH_NOT_BUNDLE" "${pl:-판정 없음}"
      return 1 ;;
  esac
  line=''
  sc=$(visual_sidecar_path "$1" 2>/dev/null) && line=$(grep -m1 '^\*\*구현 승인\*\*: ' "$sc" 2>/dev/null || true)
  src=$(printf '%s\n' "$line" | sed -nE 's/^.* — 사람 답 ([A-Za-z0-9._#-]+\.md)[[:space:]]*$/\1/p')
  if [ -z "$src" ]; then
    printf '구현 승인 줄에 사람 답 출처 꼬리가 없다'
    return 1
  fi
  if ! latest=$(visual_publish_latest_verdict_record); then
    printf '출처 꼬리 %s 가 가리킬 S2P 의 시각-판정 기록이 이 런에 없다' "$src"
    return 1
  fi
  if [ "${latest##*/}" != "$src" ]; then
    printf '출처 꼬리 %s 가 가장 마지막 시각-판정 기록 %s 이 아니다' "$src" "${latest##*/}"
    return 1
  fi
  if ! visual_publish_person_answer "$latest" '승인' >/dev/null; then
    printf '시각-판정 기록 %s 에 대한 사람의 마지막 답이 「승인」 이 아니다' "$src"
    return 1
  fi
  if ref=$(visual_publish_standing_refusal); then
    ref=${ref#*$'\t'}; rec=${ref%%$'\t'*}
    printf '시각 발행 단계 중단 기록 %s 에 사람이 남긴 「%s」 답이 서 있다' "${rec##*/}" "${ref#*$'\t'}"
    return 1
  fi
  return 0
}

visual_approval_route_hint() {
  # visual_approval_route_hint — where a person goes to approve the screens:
  # in a run with the publish stage, the stage's latest `시각-판정` record,
  # answered `승인`; otherwise the fixed seat's /cc-cmds:visual. While the
  # design system waits for a person (`visual_confirm_waiting`) the screens
  # wait on it whatever the plan holds, so that is read first: a run with the
  # publish stage is pointed at the stage's latest `디자인-시스템-판정`
  # record, and a run without it gets the morning report sentence
  # (`VISUAL_DS_WAIT_REPORT`), since a screen approval written at the fixed
  # seat stays void while the line waits.
  #
  # AN APPROVAL THAT WAITS ON THE DESIGN DOCUMENT IS NOT A PERSON'S TO GIVE
  # AGAIN. The predicate's first line `승인 보류 — 설계 문서 반영 대기` says the
  # approved screens are still being written into the document; in a run with
  # the publish stage that is the approval-reflection re-convergence's work, so
  # the person is told to wait, and in a run without it the fixed seat's
  # `/cc-cmds:visual <문서> 구현 승인` is run again to write them. The wait
  # holds only while the sidecar's `**구현 승인**` line carries the
  # ` — 사람 답 <record>` tail the publish stage writes — the line the gate's
  # entry predicate reads too: an approval with no tail
  # is an interactive reflection that stopped before its sidecar write, which
  # neither the router nor the gate's entry predicate dispatches, so even a run
  # with the publish stage points the person at that command again. A first
  # line `승인 보류 — 설계 문서 반영 실패` says that writing stopped, and the
  # reflection's halt record is what a person answers only when the
  # `**구현 승인**` line's tail names this run's latest `시각-판정` record — the
  # gate entry predicate's condition 1. Any other tail, or none, is an attempt
  # the carried-answer branch let in (its stop offers no option, and an answer
  # to it passes the entry predicate in no run) or a run without the publish
  # stage, so the person runs `/cc-cmds:visual <문서> 구현 승인` again once the
  # run has ended.
  #
  # AN APPROVAL OF THIS RUN THAT BROKE ON ITS INPUTS IS ASKED AGAIN BY THE
  # STAGE. In a run with the publish stage, when `visual_publish_redispatch_holds`
  # holds — the verdict is an input bundle mismatch and the line was written on
  # a person's `승인` to the run's latest `시각-판정` with no refusal standing —
  # the router dispatches the publish stage again, so the person is told to
  # answer the new `시각-판정` record that stage leaves, not the old one.
  local latest pl sc dl tl
  if visual_confirm_waiting "${DOC:-}"; then
    if ! manifest_has_visual_publish_step; then
      printf '%s' "$VISUAL_DS_WAIT_REPORT"
    elif latest=$(visual_publish_latest_record '디자인-시스템-판정'); then
      printf '디자인 시스템이 사람 확인을 기다린다 — 시각 발행 단계(S2P)의 디자인-시스템-판정 중단 기록 %s 에 사람이 답하세요' "$latest"
    else
      printf '디자인 시스템이 사람 확인을 기다린다 — 시각 발행 단계(S2P)가 디자인-시스템-판정 중단 기록을 남길 때까지 기다렸다가, 그 기록에 사람이 답하세요'
    fi
    return 0
  fi
  pl=''
  [ -z "${DOC:-}" ] || pl=$(bash "$ORCH_DIR/visual-check.sh" approval "$DOC" 2>/dev/null | sed -n 1p)
  case "$pl" in
    '승인 보류 — 설계 문서 반영 대기'*)
      dl=''
      sc=$(visual_sidecar_path "${DOC:-}" 2>/dev/null) && dl=$(grep -m1 '^\*\*구현 승인\*\*: ' "$sc" 2>/dev/null)
      if manifest_has_visual_publish_step; then
        case "$dl" in
          *' — 사람 답 '*) ;;
          *)
            printf '승인한 화면을 설계 문서에 반영하던 대화형 실행이 멈췄고 이 런은 그 반영을 파견하지 않습니다 — 고정 좌석에서 /cc-cmds:visual %s 구현 승인 을 다시 실행해 반영을 이어 가세요' "${DOC:-<문서>}"
            return 0 ;;
        esac
        printf '승인한 화면을 설계 문서에 반영하는 중이라 사람이 할 일은 없습니다 — 시각 발행 단계(S2P)의 승인 화면 반영 재수렴이 끝날 때까지 기다리세요'
      else
        printf '승인한 화면이 아직 설계 문서에 반영되지 않았습니다 — 고정 좌석에서 /cc-cmds:visual %s 구현 승인 을 다시 실행해 반영하세요' "${DOC:-<문서>}"
      fi
      return 0 ;;
    '승인 보류 — 설계 문서 반영 실패'*)
      dl=''
      sc=$(visual_sidecar_path "${DOC:-}" 2>/dev/null) && dl=$(grep -m1 '^\*\*구현 승인\*\*: ' "$sc" 2>/dev/null || true)
      tl=$(printf '%s\n' "$dl" | sed -nE 's/^.* — 사람 답 ([A-Za-z0-9._#-]+\.md)[[:space:]]*$/\1/p')
      latest=''
      if manifest_has_visual_publish_step; then
        latest=$(visual_publish_latest_verdict_record) || latest=''
      fi
      if [ -z "$tl" ] || [ -z "$latest" ] || [ "$tl" != "${latest##*/}" ]; then
        printf '승인한 화면을 설계 문서에 반영하다 멈췄고 그 중단 기록에는 답을 받을 수 없습니다 — 그 기록에 답하지 말고, 런이 끝난 뒤 고정 좌석에서 /cc-cmds:visual %s 구현 승인 을 다시 실행해 반영을 이어 가세요' "${DOC:-<문서>}"
        return 0
      fi
      if latest=$(visual_publish_latest_record 'Step 3 승인 화면 반영'); then
        printf '승인한 화면을 설계 문서에 반영하다 멈췄습니다 — 승인 화면 반영 중단 기록 %s 에 사람이 답하세요' "$latest"
      else
        printf '승인한 화면을 설계 문서에 반영하다 멈췄습니다 — 승인 화면 반영 중단 기록에 사람이 답하세요'
      fi
      return 0 ;;
  esac
  if manifest_has_visual_publish_step && visual_publish_redispatch_holds "${DOC:-}" >/dev/null; then
    printf '교대가 시각 발행 단계(S2P)를 다시 보낸다 — 그 단계가 새 `시각-판정` 기록을 남기면 그 기록에 답하라'
    return 0
  fi
  if manifest_has_visual_publish_step; then
    if latest=$(visual_publish_latest_verdict_record); then
      printf '시각 발행 단계(S2P)의 시각-판정 중단 기록 %s 에 사람이 「승인」 으로 답해 그 단계가 출처 꼬리 달린 구현 승인 줄을 쓰게 하세요' "$latest"
    else
      printf '시각 발행 단계(S2P)가 시각-판정 중단 기록을 남길 때까지 기다렸다가, 그 기록에 사람이 「승인」 으로 답하세요'
    fi
    return 0
  fi
  printf '고정 좌석에서 /cc-cmds:visual 로 화면을 승인해 사이드카에 구현 승인 줄을 다시 쓰세요'
}

visual_approval_verdict() {
  # visual_approval_verdict <orchestrator dir> — the one approval verdict the
  # gate and the driver both print: the helper's first line when the approval
  # holds and its provenance stands, otherwise the reason it does not. The
  # helper's `approval` does not read the design system's confirmation line —
  # the interactive seat keeps working over a waiting one — so this unattended
  # verdict reads `confirm` itself and voids a holding approval while the
  # design system waits for a person (`visual_confirm_waiting`).
  local out rc=0 why
  [ -n "${DOC:-}" ] || { printf '승인 없음 — 이 런에 설계 문서가 없다'; return 1; }
  out=$(bash "$1/visual-check.sh" approval "$DOC" 2>&1) || rc=$?
  if [ "$rc" = "0" ] && visual_confirm_waiting "$DOC"; then
    printf '승인 무효 — 디자인 시스템 확인 대기'
    return 1
  fi
  if [ "$rc" = "0" ] && ! why=$(visual_approval_provenance "$out"); then
    printf '%s' "$why"
    return 1
  fi
  printf '%s' "$(printf '%s\n' "$out" | sed -n 1p)"
  [ "$rc" = "0" ]
}

visual_approval_why() {
  # visual_approval_why — 0 when the document's visual sidecar carries the
  # implementation approval and, in a run with the publish stage, a person's
  # answer stands behind it. Prints the verdict line either way, so a park can
  # say why it waits.
  visual_approval_verdict "$ORCH_DIR"
}

# The morning report line of a fixed-graph run whose design system waits for a
# person. Such a run never dispatches the publish stage, so the screen slices
# stay held; the line names where the answer is given and never tells the
# person to remove the waiting line.
readonly VISUAL_DS_WAIT_REPORT='디자인 시스템이 사람 확인을 기다린다 — 라우팅이 켜진 런에서 디자인 시스템 판정에 답한다'

visual_arm() {
  local plugin_dir skill_file cmd src rc pred class acct prior prior_class om ro re
  manifest_has_visual_step || return 0
  plugin_dir=$(cd "$ORCH_DIR/.." && pwd)
  skill_file="$plugin_dir/skills/visual-unattended/SKILL.md"
  if [ ! -f "$skill_file" ]; then
    report_append "시각" "$skill_file 가 없다 — 시각 단계를 띄우지 않았고, 화면 슬라이스는 승인 술어로만 판단한다"
    return 1
  fi
  prior=$(run_section_rows 'stage-result' | { grep -F '| 스테이지=S2V |' || true; } | tail -1)
  if [ -n "$prior" ]; then
    prior_class=$(printf '%s' "$prior" | tr '|' '\n' | sed -n 's/^ *종단 부류=//p' | sed 's/[[:space:]]*$//' | tail -1)
    if visual_confirm_waiting "$DOC"; then
      report_append "시각" "$VISUAL_DS_WAIT_REPORT"
      return 1
    fi
    if [ "$prior_class" = "정상 완료" ] && visual_sidecar_reviewed "$DOC"; then
      log "S2V 건너뜀 — 이 런의 시각 단계가 이미 끝났고 사이드카가 검토 통과다 ($DOC_KEY)"
      return 0
    fi
    report_append "시각" "이 런의 시각 단계가 이미 종단 부류 ${prior_class:-미상} 로 끝났다 — 다시 파견하지 않는다"
    return 1
  fi
  cmd="/cc-cmds:visual-unattended $DOC"
  src=0
  rm -f "$RUN_DIR/S2V.rc"
  visual_sidecar_snapshot "$DOC" > "$RUN_DIR/S2V.sidecar-before" 2>/dev/null || : > "$RUN_DIR/S2V.sidecar-before"
  dispatch_stage S2V "$(alias_root "$(home_alias)")" "$cmd" || src=$?
  if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
    report_append "시각" "시각 단계를 띄우지 못했다 — $STAGE_SPAWN_PARK_REASON"
    return 1
  fi
  [ "$src" = "0" ] || (exit "$src")
  rc=$(cat "$RUN_DIR/S2V.rc" 2>/dev/null || printf '1')
  if predicate_visual S2V; then pred=0; else pred=1; fi
  class=$(classify_termination S2V "$rc" "$pred")
  acct=$(stage_account_of S2V)
  om=$(stage_org_moves_of S2V); ro=$(stage_reattach_org_of S2V); re=$(stage_reattach_ctx_of S2V)
  visual_row_pieces visual "$(stage_log_path S2V)" \
    "세그먼트=-" "스테이지=S2V" "파견 id=S2V" "종류=visual" "종료 코드=$rc" \
    "아티팩트 술어 결과=$pred" "실행 버전=$(stage_attempt_pinned S2V)" \
    "세션 id=$(stage_session_id "S2V")" "부모=$(stage_parent_id)" \
    "압축 창=$(stage_window_of S2V)" "레인=$(stage_lane_of S2V)" ${acct:+"계정=$acct"} \
    ${om:+"조직 이동=$om"} ${ro:+"재부착 조직=$ro"} ${re:+"재기록 추정=$re"} "기록자=드라이버" \
    "effort=$(stage_effort_rec_of S2V)" "서빙 모델=$(stage_served_model_of "$(stage_log_path S2V)")" \
    "종단 부류=$class" "실패 서명=$(row_signature S2V visual "$class" - -)"
  ledger_row 'stage-result' "${VISUAL_ROW_PIECES[@]}"
  absorb_stage_judgment S2V S2V "$(home_alias)"
  visual_overwrite_report "$DOC" "$RUN_DIR/S2V.sidecar-before"
  if [ "$pred" = "0" ] && [ "$class" = "정상 완료" ] && visual_confirm_waiting "$DOC"; then
    report_append "시각" "$VISUAL_DS_WAIT_REPORT"
    spawn_lineage_release S2V
    return 0
  fi
  if [ "$pred" = "0" ] && [ "$class" = "정상 완료" ]; then
    report_append "시각" "밤의 시각 단계 완료 — 화면 슬라이스는 고정 좌석의 구현 승인을 기다린다"
    spawn_lineage_release S2V
    return 0
  fi
  if [ "$class" = "의도된 park" ] && visual_halt_is_ds_wait "$(halt_record_path S2V)"; then
    report_append "시각" "$VISUAL_DS_WAIT_REPORT"
    return 1
  fi
  report_append "시각" "시각 단계가 종단 부류 $class 로 끝났다 — 화면 슬라이스만 기다리고 나머지는 평소대로 간다"
  return 1
}

visual_halt_is_ds_wait() {
  # visual_halt_is_ds_wait <halt record> — 0 when the record is the visual
  # stage's `system-mismatch` halt for a design system waiting for a person:
  # its `**관측 상세**` carries `경우=디자인 시스템 확인 대기`, the case a plan
  # without the publish stage stops on.
  [ -f "$1" ] || return 1
  case "$(grep -E '^\*\*관측 상세\*\*:' "$1" 2>/dev/null || true)" in
    *'경우=디자인 시스템 확인 대기'*) return 0 ;;
  esac
  return 1
}

visual_sidecar_snapshot() {
  # visual_sidecar_snapshot <document path> — the lines of this document's
  # sidecar a regeneration may erase: its `**구현 승인**` line and each
  # screen's `**아티팩트**` URL. Nothing when there is no sidecar.
  local sc
  sc=$(visual_sidecar_path "$1") || return 0
  [ -f "$sc" ] || return 0
  grep -E '^\*\*구현 승인\*\*:' "$sc" 2>/dev/null | sed -n 1p | sed 's/^/승인 /'
  sed -nE 's/^\*\*아티팩트\*\*:[[:space:]]*(https?:[^[:space:]]+)[[:space:]]*$/URL \1/p' "$sc" 2>/dev/null
  return 0
}

visual_overwrite_report() {
  # visual_overwrite_report <document path> <snapshot before the dispatch> —
  # the morning report lines for what a regeneration after a person's design
  # system approval erased from a `발행됨` sidecar: the `**구현 승인**` the
  # sidecar no longer carries, and each published screen URL it no longer
  # names, now an orphan artifact. Nothing when nothing was erased.
  local before="$2" after url
  [ -s "$before" ] || return 0
  after=$(visual_sidecar_snapshot "$1")
  if grep -q '^승인 ' "$before"; then
    case $'\n'"$after" in
      *$'\n''승인 '*) ;;
      *) report_append "시각" "다시 생성한 시각 단계가 발행된 사이드카를 덮어써 구현 승인 줄이 사라졌다 — 새 화면은 다시 승인을 받아야 한다" ;;
    esac
  fi
  while IFS= read -r url; do
    [ -n "$url" ] || continue
    case $'\n'"$after"$'\n' in
      *$'\n'"URL $url"$'\n'*) continue ;;
    esac
    report_append "시각" "다시 생성한 시각 단계가 사이드카에서 지운 발행 아티팩트 URL 이 고아로 남았다 — $url"
  done <<EOF
$(sed -n 's/^URL //p' "$before")
EOF
}

# ---------------------------------------------------------------------------
# State machine
# ---------------------------------------------------------------------------
# The walk and its single end. The body keeps every `return` it had — the
# design, audit, split and plan stops all leave from inside it — and this is the
# one place they all pass on the way out. Called plainly rather than under `||`,
# so `set -e` still ends the body on an unguarded failure; that exit goes
# through the EXIT trap, which calls the same end.
main_loop() {
  RUN_END_ARMED=1
  main_loop_body
  run_end_record || true
}

s2_audit_attempt() {
  # s2_audit_attempt <audit command> — one S2 audit dispatch and its row, with
  # the continuation a hollow success earns. The pass marker rides on the
  # launch (`audit_pass_of`). Returns 0 when the audit ended `정상 완료`, 1
  # when the run parked.
  local audit_cmd2="$1"
  local src2=0
  CC_PIPELINE_AUDIT_PASS="$(audit_pass_of S2)" \
    dispatch_stage S2 "$(alias_root "$(home_alias)")" "$audit_cmd2" || src2=$?
  # `S2.rc` is absent after a declined launch, and the line below reads that as
  # 1 — a crash. The router's answer is not a crash.
  if [ "$src2" = "$STAGE_SPAWN_PARK_RC" ]; then
    park_router "S2" "S2" run
    return 1
  fi
  [ "$src2" = "0" ] || (exit "$src2")
  local rc2 pred2 class2 acct2 sk2 rq2
  rc2=$(cat "$RUN_DIR/S2.rc" 2>/dev/null || printf '1')
  if predicate_audit S2; then pred2=0; else pred2=1; fi
  class2=$(classify_termination S2 "$rc2" "$pred2")
  acct2=$(stage_account_of S2)
  # `골격급` and `재수렴 요청` by the helpers the gate's own audit row uses, so
  # the two writers file one audit alike.
  sk2=$(audit_skeleton_fence_skeletal); sk2=${sk2:-미상}
  rq2=$(audit_row_request "$sk2" "$class2" S2)
  local om2 ro2 re2
  om2=$(stage_org_moves_of S2); ro2=$(stage_reattach_org_of S2); re2=$(stage_reattach_ctx_of S2)
  local dsf2; dsf2=$(doc_size_field S2)
  ledger_row 'stage-result' "세그먼트=-" "스테이지=S2" "파견 id=S2" "종류=audit" "종료 코드=$rc2" \
    ${dsf2:+"$dsf2"} "아티팩트 술어 결과=$pred2" "실행 버전=$(stage_attempt_pinned S2)" \
      "세션 id=$(stage_session_id "S2")" "부모=$(stage_parent_id)" \
      "압축 창=$(stage_window_of S2)" "레인=$(stage_lane_of S2)" ${acct2:+"계정=$acct2"} \
      ${om2:+"조직 이동=$om2"} ${ro2:+"재부착 조직=$ro2"} ${re2:+"재기록 추정=$re2"} "기록자=드라이버" \
      "effort=$(stage_effort_rec_of S2)" "서빙 모델=$(stage_served_model_of "$(stage_log_path S2)")" \
      "골격급=$sk2" "재수렴 요청=$rq2" \
      "종단 부류=$class2" "실패 서명=$(row_signature S2 audit "$class2" - -)"
  absorb_stage_judgment S2 S2 "$(home_alias)"
  # Every audit attempt leaves its `감사 공시` row, by the gate's own builder;
  # a re-audit is dispatched through this same place and gets its row here too.
  run_gate_call gate_record_audit_disclosure S2 "$(stage_attempt_pinned S2)" || true
  # Keyed on the stage for the reason the design stage's absorber is.
  case "$class2" in
    '정상 완료') : ;;
    '의도된 park') RUN_END_HALT_STAGE=S2; park "S2" run 무효화 "게이트 park" "중단 기록 존재" "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "S2")" 2>/dev/null)"; return 1 ;;
    '공허한 성공')
      if continue_or_park S2 S2 - S2 "$(alias_root "$(home_alias)")" \
           "$audit_cmd2" \
           "감사 리더 리포트와 종단 문면도 정지 기록도 없다" "$(home_alias)" -- predicate_audit; then
        :
      else
        [ "$CONTINUE_CLASS" != "라우터 판정" ] || { park_router "S2" "S2" run "$CONTINUE_PARK_REASON"; return 1; }
        [ -z "$CONTINUE_BLOCKED" ] || { park "S2" run 막힘 "게이트 park" "$CONTINUE_PARK_REASON"; return 1; }
        park "S2" run 무효화 "게이트 park" "$CONTINUE_PARK_REASON" "${CONTINUE_PARK_RECALL:-(없음)}"; return 1
      fi ;;
    *) park "S2" run 무효화 "게이트 park" "종단 부류 $class2"; return 1 ;;
  esac
  spawn_lineage_release S2
  return 0
}

s2_last_audit_field() {
  # s2_last_audit_field <field> — that field of this run's last driver audit
  # row (`스테이지=S2`), the first attempt's or a continuation's.
  run_section_rows 'stage-result' | { grep -F '| 스테이지=S2 |' || true; } | tail -1 \
    | tr '|' '\n' | sed -n "s/^ *$1=//p" | sed 's/[[:space:]]*$//' | tail -1
}

s2_skeleton_reconverge() {
  # s2_skeleton_reconverge — the re-convergence an audit that counted
  # skeleton-grade items asks for, under stage and dispatch id `S2R`. Each
  # cycle's re-convergence is the last `S2R` row after this run's last S2 audit
  # row; with no S2 audit row in this run (a resumed run whose earlier fence
  # asked for a re-convergence) every `S2R` row of the run counts as after it.
  # Such a row that ended normally means this cycle's re-convergence is done
  # (a resumed run), so it is not dispatched again; any other ending parks the
  # run; no such row dispatches it. Returns 0 when the document has been
  # re-converged, 1 when the run parked.
  local sid=S2R prior pclass src rclass
  prior=$( { run_section_rows 'stage-result' || true; } | awk -v sid="$sid" '
    index($0, "| 스테이지=S2 |") && index($0, "| 종류=audit ") { last = "" ; next }
    index($0, "| 파견 id=" sid " |") { last = $0 }
    END { if (last != "") print last }')
  if [ -n "$prior" ]; then
    pclass=$(manifest_row_fields "$prior" '종단 부류')
    if [ "$pclass" = "정상 완료" ]; then
      log "S2 — $sid 는 이 런에서 이미 정상 종단했다 — 다시 띄우지 않는다"
      return 0
    fi
    RUN_END_HALT_STAGE="$sid"
    park "$sid" run 무효화 "게이트 park" \
      "이 런의 골격급 재수렴이 이미 종단 부류 ${pclass:-미상} 로 끝났다 — 다시 띄우지 않는다" \
      "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "$sid")" 2>/dev/null)"
    return 1
  fi
  src=0
  CC_SPAWN_PARK_TARGET="$sid" stage_spawn "$sid" "$(alias_root "$(home_alias)")" \
    "/cc-cmds:design-reconverge $(doc_arg) 감사 골격급" || src=$?
  if [ "$src" = "$STAGE_SPAWN_PARK_RC" ]; then
    park_router "$sid" "$sid" run; return 1
  fi
  [ "$src" = "0" ] || (exit "$src")
  stage_wait_all "$sid"
  spawn_lineage_release "$sid"
  if predicate_reconverge "$sid"; then
    rclass=$(classify_termination "$sid" "$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')" 0)
  else
    rclass=$(classify_termination "$sid" "$(cat "$RUN_DIR/$sid.rc" 2>/dev/null || printf '1')" 1)
    [ "$rclass" != "정상 완료" ] || rclass='공허한 성공'
  fi
  reconverge_row - "$sid" "$rclass"
  if [ "$rclass" != "정상 완료" ]; then
    RUN_END_HALT_STAGE="$sid"
    park "$sid" run 무효화 "게이트 park" "골격급 재수렴이 종단 부류 $rclass 로 끝났다" \
      "$(sed -n 's/^\*\*재호출 명령\*\*: //p' "$(halt_record_path "$sid")" 2>/dev/null)"
    return 1
  fi
  report_append "재수렴" "S2 — 감사가 센 골격급 항목으로 문서를 다시 수렴했다 ($sid)"
  return 0
}

s2_audit_run() {
  # s2_audit_run <audit command> <first act: audit|reconverge> — the audit and
  # the skeletal re-convergence it may ask for. An audit that ends `정상 완료`
  # with `재수렴 요청=예` is followed by `s2_skeleton_reconverge` and a re-audit
  # under the same stage id; the loop turns until the key's re-convergences
  # reach `AUDIT_SKELETAL_RECONVERGE_CAP`. An audit at the cap that still counts
  # skeleton-grade items leaves them in the document's open issues and the run
  # goes on, with one line in the report. Returns 0 when the audit has
  # concluded, 1 when the run parked.
  local cmd="$1" next="${2:-audit}" lsk
  while :; do
    if [ "$next" = "reconverge" ]; then
      s2_skeleton_reconverge || return 1
    fi
    s2_audit_attempt "$cmd" || return 1
    if [ "$(s2_last_audit_field '재수렴 요청')" != '예' ]; then
      lsk=$(s2_last_audit_field '골격급')
      case "$lsk" in ''|*[!0-9]*) lsk=0 ;; esac
      if [ "$lsk" -ge 1 ] && [ "$(s2_last_audit_field '종단 부류')" = '정상 완료' ]; then
        report_append "감사" "S2 — 재수렴 상한(${AUDIT_SKELETAL_RECONVERGE_CAP}회)에 닿아 골격급 ${lsk}건을 미해결 이슈로 두고 계속한다"
      fi
      return 0
    fi
    log "S2 — 감사가 골격급 $(s2_last_audit_field '골격급')건을 세고 재수렴을 요청했다"
    next=reconverge
  done
}

s2_audit_next_from_fence() {
  # s2_audit_next_from_fence — for a document whose audit report predates this
  # run (no audit row here): `reconverge` when the report's single fence is a
  # first pass that counted skeleton-grade items over the document's present
  # bytes, `audit` when it counted them over other bytes, nothing otherwise —
  # the report then stands as today and the audit is skipped. The round is read
  # before the digest: a re-audit fence an earlier run left is skipped whether
  # or not it reached the cap and whether or not the document moved — its
  # remaining skeleton-grade items sit in the document's open issues
  # (`골격급: 예`). The cap counts this run's ledger's re-convergence rows, so it
  # holds within one run: what an earlier run left of it is not carried over.
  local n round sha cur
  n=$(audit_skeleton_fence_skeletal)
  case "$n" in ''|*[!0-9]*) return 0 ;; esac
  [ "$n" -ge 1 ] || return 0
  round=$(audit_skeleton_fence_field '회차')
  [ "$round" = "최초" ] || return 0
  sha=$(audit_skeleton_fence_field '문서 sha256')
  cur=$(whole_digest 2>/dev/null || true)
  if [ "$sha" != "$cur" ]; then
    printf 'audit'
  else
    printf 'reconverge'
  fi
}

main_loop_body() {
  log "런 시작 run-id=$RUN_ID doc=$DOC slug=$SLUG base=$BASE"
  # The two the morning reads. They describe the TARGET BASE — its HEAD at
  # kickoff and whether that worktree was clean — not the code that judged the
  # run; the gate's `run` row records that separately in its three version
  # fields. These do not detect a mid-run change either; they record what the
  # run started from, which is what lets the morning tell a clean night apart
  # from one that ran against an unreviewed working copy.
  #
  # `--no-optional-locks`: a plain `git status` rewrites the index and locks it
  # for a quarter of a second, which is enough to fail a concurrent
  # `git pull --ff-only` — the command every apply in this tree uses.
  ledger_row 'run' "run-id=$RUN_ID" "시작=$(now_iso)" "설계 문서=$DOC_KEY" \
    "전체 sha256=$(whole_digest)" \
    "강제 코드=$( { cd "$BASE" 2>/dev/null && git --no-optional-locks rev-parse HEAD 2>/dev/null; } || printf '(미상)')" \
    "베이스 청결=$( { cd "$BASE" 2>/dev/null && [ -z "$(git --no-optional-locks status --porcelain 2>/dev/null)" ]; } && printf '예' || printf '아니오')" \
    "RUN_DIR=$RUN_DIR" "보고서=$(report_path)"
  report_append "개시" "run-id=$RUN_ID · 문서 $DOC_KEY · 권한 절단점 $(grant_field "$RUN_ID" '권한 절단점')"

  # S0 — see `s0_arm`; a no-op unless the provenance row's `원인=` is `P0잔존`. S1
  # DESIGN — see `design_arm`. A non-zero return from either means the run was
  # parked there and goes no further.
  s0_arm || return 0
  design_arm || return 0

  # S2 AUDIT — headless, one pass. Runs before any segment, so the freeze window
  # never overlaps a sibling worktree creation on the first pass. No worktree is
  # removed while the run walks: removal waits for the run-complete cleanup.
  # AN AUDIT THAT ALREADY HAPPENED IS NOT REDONE. This dispatch had no predicate
  # in front of it, so a document a person had already audited by hand was
  # audited again — billed, and with its findings routed a second time into the
  # unresolved bucket that only a person can empty. The kickoff freezes a step
  # graph and takes an approval for it, but the driver never reads that graph,
  # so the approval could not express "the audit is done".
  #
  # The check is the ARTIFACT half of `predicate_audit`. The other half reads
  # this stage's own stream, which by definition does not exist before the
  # dispatch, so only the artifact can answer beforehand. A false negative costs
  # one audit; a false positive would skip an audit that was never run, so the
  # test is the narrow one — a reader report for THIS document slug.
  # NO DOCUMENT, NO AUDIT. The audit arm requires a document path and halts in
  # its first step without one; that halt classifies as an intended park with
  # RUN scope, so the whole run ended here and never reached a segment plan.
  # Four of the five anchor kinds normally carry no document, which made the
  # manifest grammar's "the document is one optional element" true on paper and
  # false in execution — a manifest that passed every check had no execution
  # path at all, and nothing at kickoff time said so.
  #
  # Skipping is the correct disposition rather than a concession: there is no
  # artifact to audit, so an audit here can only fail. Recorded as an autonomous
  # decision for the same reason the sibling skip below is.
  #
  # A `solo` RUN THAT DESIGNED ITS OWN DOCUMENT IS NOT AUDITED. The light path
  # is a lead's summary frozen and implemented without the audit, and the
  # router path gets that from a graph with no audit step; this driver never
  # reads the graph, so the tier decides here. It is the tier and
  # `design_required` together, not the absence of an audit step: a run anchored
  # on a document written outside it is still audited, and so is every plan
  # frozen before `solo` existed. No ledger row — leaving the audit out was the
  # frozen plan's decision, not one this run made, and the gate's `설계 티어`
  # row already carries `감사=없음`.
  #
  # THE FREEZE IS CHECKED HERE BECAUSE NOTHING AFTER THIS CHECKS IT. The segment
  # plan does not read the status line, so a document left unfrozen — a stage
  # that wrote it and died before the freeze edit — would go straight to
  # implementation. Parked instead, neither audited nor implemented.
  local s2_next=""
  if [ "$(manifest_design_tier)" = "solo" ] && [ "$(manifest_plan_field '.design_required')" = "true" ]; then
    if doc_is_frozen "$DOC"; then
      log "S2 감사 건너뜀 — solo 티어 런이 설계한 동결 문서다 ($DOC_KEY)"
      report_append "감사" "건너뜀 — solo 티어 런이 설계한 문서는 감사하지 않는다 ($DOC_KEY)"
    else
      park "S2" run 무효화 "게이트 park" "설계 문서가 동결돼 있지 않다 — 동결되지 않은 문서로 감사 없이 구현하지 않는다"
      return 0
    fi
  elif [ -z "$DOC" ]; then
    log "S2 감사 건너뜀 — 이 런에는 설계 문서가 없다 (앵커 종류 $ANCHOR_KIND)"
    ledger_row '자율 승인' "kind=audit-composition" "결정=감사 스테이지를 띄우지 않는다" \
      "기각된 대안=빈 문서 인자로 감사를 띄운다" "등급=1" \
      "기준=이 런의 매니페스트가 설계 문서를 선언하지 않는다" \
      "되돌리는 법=매니페스트에 설계 문서를 적고 런을 다시 킥오프한다" \
      "근거=앵커 종류 $ANCHOR_KIND · 앵커 키 $ANCHOR_KEY"
  elif manifest_split_run \
       && [ "$(s2_last_audit_field '종단 부류')" = "정상 완료" ]; then
    # A RUN ENDING AT THE SPLIT SKIPS ONLY AN AUDIT IT RAN ITSELF. A reader report
    # on disk names the slug, not the bytes it read, and such a run publishes
    # tickets after this — so a report left by an earlier run over an earlier revision
    # would send a document nobody audited to the tracker. The run's own
    # finished audit row is the evidence instead, and the split checks it again.
    #
    # AND ONLY ONE THAT CONCLUDED (`gate_audit_concluded`): an audit that asked
    # for its skeletal re-convergence goes on to it, and one a re-convergence
    # came after is audited again.
    case "$(run_gate_call gate_audit_wait_of S2 2>/dev/null || true)" in
      '')     log "S2 감사 건너뜀 — 이 런의 감사가 이미 완주했다 ($DOC_KEY)" ;;
      골격급) s2_next=reconverge ;;
      *)      s2_next=audit ;;
    esac
  elif ! manifest_split_run && [ -n "$DOC_SLUG" ] \
       && ls "$DOC_BASE/docs/design-audit/$DOC_SLUG".reader-*.md >/dev/null 2>&1; then
    # A READER REPORT SKIPS THE AUDIT ONLY WHEN NOTHING SAYS IT OWES MORE. With
    # an audit row in this run, the rows decide as on the base path; without
    # one, the report's own fence does (`s2_audit_next_from_fence`).
    if [ -n "$(s2_last_audit_field '종단 부류')" ]; then
      case "$(run_gate_call gate_audit_wait_of S2 2>/dev/null || true)" in
        '')     ;;
        골격급) s2_next=reconverge ;;
        *)      s2_next=audit ;;
      esac
    else
      s2_next=$(s2_audit_next_from_fence)
    fi
    if [ -z "$s2_next" ]; then
      log "S2 감사 건너뜀 — 이 문서의 감사 리포트가 이미 있다 ($DOC_SLUG)"
      ledger_row '자율 승인' "kind=audit-composition" "결정=감사 스테이지를 띄우지 않는다" \
        "기각된 대안=다시 감사한다" "등급=1" "기준=이 문서 슬러그의 리더 리포트가 이미 존재한다" \
        "되돌리는 법=그 리포트를 옮기고 런을 다시 킥오프한다" \
        "근거=$DOC_BASE/docs/design-audit/$DOC_SLUG.reader-*.md"
    fi
  else
    s2_next=audit
  fi
  if [ -n "$s2_next" ]; then
    # A base document is audited as one: `--base` tells the audit to read the
    # base grammar, and only a base run carries it.
    local audit_cmd2="/cc-cmds:design-audit-unattended $DOC"
    [ "$(manifest_design_scope)" = "base" ] && audit_cmd2="$audit_cmd2 --base"
    s2_audit_run "$audit_cmd2" "$s2_next" || return 0
  fi

  # A BASE OR TICKET-DELIVERY RUN ENDS AT THE SPLIT. Its graph has no segment:
  # each ticket is designed and implemented by a later run, so after the audit —
  # run here or skipped because a reader report already exists — the split runs
  # and the driver returns before the segment plan on every path.
  if manifest_split_run; then
    split_arm || true
    return 0
  fi

  # S2V — the plan's visual step, when it has one. Its outcome decides nothing
  # here: the walk asks every screen slice the approval predicate itself.
  visual_arm || true

  # S3 SEGMENT-PLAN — routed by the three-branch predicate.
  #
  # A field-complete declaration means the SHELL builds the plan and the planner
  # is never dispatched: there is no judgement, so there is nothing to gate. The
  # gate exists only on the branch that still relies on one.
  local branch
  # The declaration lives IN a document, so a run without one has no declaration
  # to read and nothing to gate. Reading it anyway pointed the scanner at an
  # empty path — where `awk` with no operand waits on stdin — which is the second
  # place a documentless run lost its execution path after the audit.
  if [ -z "$DOC" ]; then
    log "선언 분기: 미통치 (설계 문서 없음 — 앵커 브리프로 계획한다)"
    plan_via_planner "$(doc_arg)" || return 0
  else
  branch=$(slicing_branch "$DOC")
  log "선언 분기: $branch"
  case "$branch" in
    '선언통치')
      plan_from_declaration "$DOC"
      report_append "계획" "선언된 슬라이싱을 축자로 채택 — 계획기 미디스패치"
      ;;
    '선언불완전')
      # A real author-grouping signal that is mechanically incomplete. Dispatch
      # the planner, and park on a false adoption flag rather than proceeding.
      SLICING_GATED=1
      plan_via_planner "$DOC" || return 0
      ;;
    *)
      plan_via_planner "$DOC" || return 0
      ;;
  esac
  fi

  # S4..S9 — a topological walk over the declared dependency graph. Both plan
  # builders emit the SAME shell-readable form, so this loop does not care which
  # branch produced it; that is what lets the declaration bypass the planner
  # without forking the execution path.
  ladder_init
  local merged=0 parked=0 landed=0 imported=0 imported_landed=0 total=0 seg files rc
  total=$(grep -c . "$RUN_DIR/plan.tsv" 2>/dev/null || printf '0')
  RUN_CYCLE_BUDGET=$(run_cycle_budget)
  ledger_row 'generation' "세대=$(generation_now)" "전체 sha256=$(whole_digest)" \
    "런 사이클 예산=$RUN_CYCLE_BUDGET" "세대 상한=$GENERATION_MAX" \
    "벽시계 마감=$( [ -n "$MANIFEST" ] && manifest_field '인가' '벽시계 마감' || printf '(없음)' )"
  local morder
  while IFS="$(printf '\t')" read -r seg repo files deps morder; do
    [ -n "$seg" ] || continue
    # A SLICE AN EARLIER RUN LANDED IS ALREADY DONE. `plan_from_declaration`
    # brought its terminal row in and put the id in `done.txt`; dispatching it
    # would build and review the same work a second time. Counted apart from
    # `merged`, which is what this run itself landed, and kept apart again in
    # `imported_landed` because the run's end counts it as landed. A slice in
    # `skipped.txt` stands at a pull request an earlier run left open: not sent
    # out again, and reported the way this run reports its own, since it still
    # waits on a person to finish it — so it never counts toward the end's
    # "every slice landed".
    if grep -qxF "$seg" "$RUN_DIR/done.txt" 2>/dev/null; then
      imported=$((imported + 1)); imported_landed=$((imported_landed + 1)); continue
    fi
    if grep -qxF "$seg" "$RUN_DIR/skipped.txt" 2>/dev/null; then
      imported=$((imported + 1))
      report_append "완성-미착지" "$seg — 이전 런이 연 PR 이 아직 머지되지 않았다. 이번 런은 다시 하지 않았고, 이 슬라이스에 기대는 슬라이스는 디스패치하지 않았다"
      continue
    fi
    # The other of the two loop heads that read the deadline.
    if past_deadline; then
      park "$seg" cone 무효화 "예산·벽시계" "벽시계 마감 경과 — 디스패치하지 않는다"
      run_deadline_end "벽시계 마감 경과 — $seg 부터 디스패치하지 않는다"
      parked=$((parked + 1)); continue
    fi
    if in_halted_radius "$seg"; then
      park "$seg" cone 무효화 "게이트 park" "앞선 적용 불명의 폭발 반경 안 — 디스패치하지 않는다"
      parked=$((parked + 1)); continue
    fi
    # A SLICE THAT OWNS A DECLARATION DEFECT is parked on its own; what depends
    # on it, by either kind, parks below because it never reaches `done.txt`.
    local _ddef
    if _ddef=$(decl_defect_of "$seg"); then
      park "$seg" cone 무효화 "게이트 park" "슬라이스 선언 결함: $_ddef"
      parked=$((parked + 1)); continue
    fi
    # Dependency guard on a serial traversal. A serial walk of a topological
    # order IS a complete DAG implementation — layers are not parallelism.
    #
    # BOTH KINDS ARE READ HERE. The driver runs one segment at a time, so a
    # merge-order successor starts only after its predecessor has landed: the
    # stricter reading of the second kind, and the one that keeps its merge in
    # declaration order without a second check at the merge.
    # The row is anchored on the slice itself, as a router's cone row is, and
    # names every unmet predecessor in `미완 선행`, so a reader that asks why
    # the slice waited — the gate's `P0잔존` selector — reads fields rather than
    # the sentence.
    if ! deps_satisfied "$deps" "$morder"; then
      local _unmet
      _unmet=$(deps_unmet_ids "$deps" "$morder")
      park "$seg" cone 무효화 "게이트 park" "선행 슬라이스가 완료되지 않음: $(deps_unmet_desc "$deps" "$morder")" \
        "" "$seg" "" "" "$_unmet"
      parked=$((parked + 1)); continue
    fi
    # A SCREEN SLICE WAITS FOR ITS SCREENS' APPROVAL, and is parked before
    # `segment_cycle` cuts its branch: a branch cut tonight would make the
    # morning's run adopt it and open with a review instead of planning it.
    if [ -n "$DOC" ] && slice_is_screen "$DOC" "$seg"; then
      local _vwhy
      if ! _vwhy=$(visual_approval_why); then
        park "$seg" cone 막힘 "시각 승인 대기" \
          "화면 슬라이스의 화면이 고정 좌석에서 구현 승인되지 않았다 — $_vwhy" \
          "" "$seg" "" "" "" 시각승인대기
        parked=$((parked + 1)); continue
      fi
    fi
    cross_repo_deps "$seg" "$deps" "$morder"
    rc=0
    segment_cycle "$seg" "$files" || rc=$?
    case "$rc" in
      0) merged=$((merged + 1)); printf '%s\n' "$seg" >> "$RUN_DIR/done.txt" ;;
      2) local g; g=$(generation_bump)
         ledger_row 'generation' "세대=$g" "전체 sha256=$(whole_digest)" "사유=구속면 다이제스트 이동"
         if [ "$g" -gt "$GENERATION_MAX" ]; then
           log "세대 상한 $GENERATION_MAX 초과 — 런을 멈추고 아침 배치로 넘긴다"
           park "$seg" run 무효화 "예산·벽시계" "세대 상한 ${GENERATION_MAX} 초과 — 재계획을 반복하지 않는다"
           RUN_HALTED=1
         else
           log "재계획 필요(세대 $g) — 남은 세그먼트를 park 하고 아침에 넘긴다"
           park "$seg" run 무효화 "자동 채택 미달" "재수렴이 구속면을 움직여 세그먼트 계획이 낡음"
         fi
         parked=$((parked + 1)) ;;
      3) # An apply of unknown outcome. The stop is the DECLARED radius and
         # nothing wider — widening it would turn one unjudgeable state into a
         # night that produced nothing, and narrowing it would let later
         # segments build on a state nobody can describe.
         radius_park "$seg" "$APPLY_PARKED_RADIUS"
         parked=$((parked + 1)) ;;
      4) # 완성-미착지. A terminal act was blocked and NOTHING else was. The
         # segment's branch, commits, review and pull request all survive, and
         # the morning report carries the command that finishes it. This arm is
         # the whole point of the anti-rule: without it these became segment
         # parks and a single cutpoint typo emptied the night.
         landed=$((landed + 1))
         report_append "완성-미착지" "$seg — 산출물은 전부 보존됐고 말단 행위 하나만 막혔다" ;;
      5) # A target stop. Only that target's applies stop, so no radius is
         # recorded, and the segment is not landed: its apply did not finish.
         parked=$((parked + 1)) ;;
      *) parked=$((parked + 1)) ;;
    esac
  done < "$RUN_DIR/plan.tsv"

  # THE FINAL COST IS THE LEDGER'S LAST `cost` ROW OF THIS RUN, not a re-sum of
  # the stage streams. The stream sum (`cat log/*.json | jq -s add`) was wrong in
  # BOTH directions on measured runs — 29x under on one, 4.5x over on another —
  # because a stream that was truncated loses its envelope and one that was
  # appended across attempts carries several. The ledger's running `누적 usd` is
  # the most durable of the three sources, so it is read rather than rebuilt.
  #
  # SCOPED TO THIS RUN'S BLOCK, NOT `ledger_last`. That helper is deliberately
  # unscoped, and this is exactly the case where that matters: a run whose only
  # terminations were settlements (`외부 종료` carries no envelope, so no `cost`
  # row is written for it) has zero `cost` rows, and an unscoped read would
  # report LAST NIGHT'S total for it. With no row in this run the figure is
  # `비용 불명`, never `0` — the same vocabulary as the settlement count beside
  # it, so a low total is never presented bare.
  local last_cost settled limit_n refusal_n
  last_cost=$( { run_section_rows 'cost' || true; } | tail -1 \
               | tr '|' '\n' | sed -n 's/^ *누적 usd=//p' | sed 's/[[:space:]]*$//' | tail -1)
  settled=$( { run_section_rows 'stage-result' || true; } | grep -cF '종단 부류=외부 종료' || true)
  if [ -n "$last_cost" ]; then
    ledger_row 'cost' "누적 usd=$last_cost" "관측 시각=$(now_iso)"
    report_append "비용" "누적 ${last_cost} USD · 정산됨(비용 불명) ${settled:-0}건"
  else
    report_append "비용" "비용 불명 — 이 런의 cost 행이 없다 · 정산됨(비용 불명) ${settled:-0}건"
  fi
  # Usage-limit deaths are counted apart and disposed of as `크래시`. The line
  # appears only when there is one, so every other run's report is unchanged.
  limit_n=$( { run_section_rows 'stage-result' || true; } | grep -cF '종단 부류=한도 종료' || true)
  if [ "${limit_n:-0}" -gt 0 ]; then
    report_append "한도 종료" "${limit_n}건 — 크래시와 같게 처분, 계정 이동 없음"
  fi
  # Model refusals likewise, on the same terms.
  refusal_n=$( { run_section_rows 'stage-result' || true; } | grep -cF '종단 부류=거절 종료' || true)
  if [ "${refusal_n:-0}" -gt 0 ]; then
    report_append "거절 종료" "${refusal_n}건 — 같은 세션 재부착 1회, 두 번째 거절은 거절 소진 park"
  fi
  # Dispatch waits, host and account apart; the line appears only when a wait
  # was counted.
  local dwait
  dwait=$(run_dispatch_wait_summary)
  [ -z "$dwait" ] || report_append "파견 대기" "$dwait"
  RUN_END_LOOP_DONE=1
  # EVERY PLANNED SLICE LANDED counts the ones an earlier run landed too: a
  # re-kicked run that merges the rest has delivered the whole plan, and an end
  # without `종료 부류=완료` sends that run to a person.
  if [ "${total:-0}" -gt 0 ] 2>/dev/null && [ $((merged + imported_landed)) -eq "$total" ]; then RUN_END_ALL_LANDED=1; fi
  run_end_record || true
  report_run_residual
  # `park` AND NOT `보류`. The two words were one: this counter holds segments the
  # driver parked, while `보류` is the disposition of a termination clause waiting
  # on a person's answer — and both appear in the same report, so the reader had
  # to guess which sense was meant on each line.
  [ "$imported" -eq 0 ] || report_append "착지 들여오기" "${imported}건 — 이전 런이 착지시킨 슬라이스라 디스패치하지 않았다"
  report_visual_migration || true
  report_append "종료" "머지 ${merged}건 · 완성-미착지 ${landed}건 · park ${parked}건 · 슬라이스 ${total}개 · 사이클 ${RUN_CYCLES}/${RUN_CYCLE_BUDGET}"
  # Run-complete cleanup, after `run_end_record` above wrote the ending row it
  # reads and with every stage collected. Not in the EXIT trap: a run that did
  # not reach this tail was interrupted and keeps its worktrees.
  wtc_run 드라이버 || true
  # The walk is over and every stage it spawned has been collected; what the run
  # still holds goes back now, unless something of it is still running.
  spawn_lease_release_run
  log "런 종료 (머지 $merged · 완성-미착지 $landed · park $parked)"
}

# THE GATE'S TERMINAL LINE, FORWARDED RATHER THAN REBUILT.
#
# The `done` file is where a run's residual actually lives — the questions left
# open and the termination clauses each of them holds — and none of it reached
# the morning report, which is the one surface a person reads. A run that ended
# with three questions outstanding and one that ended with none wrote the same
# report. The gate already composed that string, so this is a hand-off rather
# than a second implementation of it; rebuilding the line here would put a second
# renderer where the two could drift.
#
# A missing file is the ordinary case — a run that never proposed done never
# wrote one — so it is silent rather than an absence worth reporting. Its own
# function so that the test harness can reach it: the walk it is called from
# needs a whole plan to run.
#
# ONCE, HOWEVER THE RUN ENDS. The walk's tail calls this on the ordinary path and
# an exit trap calls it on every other one — a `die`, a signal, a budget stop —
# because the walk's tail was the only caller and a run that halted anywhere else
# left the `done` file on disk and the morning report without it, which is the
# one surface a person actually reads. The two callers overlap on a run that ends
# normally, so the flag file below is what keeps the same terminal line from
# reaching the report twice.
report_run_residual() {
  [ -n "${RUN_DIR:-}" ] || return 0
  [ -f "$RUN_DIR/done" ] || return 0
  if [ ! -e "$RUN_DIR/residual-reported" ]; then
    : > "$RUN_DIR/residual-reported"
    report_append "종료 잔여" "$(cat "$RUN_DIR/done")"
  fi
  report_surface_unapproved || true
}

# THE ENFORCEMENT SURFACES NOBODY APPROVED, ONCE, HOWEVER THE RUN ENDS.
#
# A segment the provenance check refused at its review or its merge is held,
# and the person who reads the morning report is the one who approves it or
# fixes the branch. The entries come from the gate's own function, which
# measures each segment that did not land again and reads the run's records for
# one whose worktree is gone, so the verdict and the next step are the gate's
# bytes. Called from `report_run_residual`, so it rides the same two callers —
# the walk's tail and the EXIT trap — behind the same `done` guard: a driver
# that exits before the run ended (a second `run.sh` on a live run id refused
# by `check_inflight`, say) has no `done` and reports nothing, and so does not
# take the flag the real end needs. The trap is set before the ledger exists,
# so no ledger writes nothing, and the flag file keeps the two callers from
# reporting twice.
report_surface_unapproved() {
  [ -n "${RUN_DIR:-}" ] || return 0
  [ -f "$RUN_DIR/done" ] || return 0
  [ -n "${LEDGER:-}" ] && [ -f "$LEDGER" ] || return 0
  [ ! -e "$RUN_DIR/surface-unapproved-reported" ] || return 0
  : > "$RUN_DIR/surface-unapproved-reported"
  local lines line
  lines=$(run_gate_call gate_surface_unapproved_report 2>/dev/null) || return 0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    report_append "${line%%$'\t'*}" "${line#*$'\t'}"
  done <<EOF
$lines
EOF
}

# THE RUN'S END ROW, WRITTEN AT ONE PLACE WHATEVER PATH THE RUN LEFT BY.
#
# The token is chosen here, from what the run actually ended on, and the
# default is `해당없음`: an ending nobody mapped goes to a person.
#
# Called from the walk's tail, from `main_loop` after the body returns and from
# the EXIT trap. The first of them that runs writes the row; the others find the
# end token already in the ledger and write nothing.
RUN_END_ARMED=""
RUN_END_HALT_STAGE=""
RUN_END_ALL_LANDED=""
RUN_END_LOOP_DONE=""
RUN_DEADLINE_ENDED=""

run_plugin_pin_id() {
  # The pinned copy's content digest — the "which code" half of a defect's
  # fingerprint. A run with no pin says so rather than leaving the field empty.
  local v=""
  [ -n "${RUN_DIR:-}" ] && v=$(awk -F'\t' '$1 == "digest" { print $2; exit }' "$RUN_DIR/plugin-pin" 2>/dev/null)
  printf '%s' "${v:-(미상)}"
}

run_end_park_cause() {
  # The `재킥 원인` of the first slice park in this run that carries one —
  # `대상미선언`, `슬라이싱` or `시각승인대기` — or nothing.
  { run_section_rows 'blocked' || true; } \
    | tr '|' '\n' | sed -n 's/^ *재킥 원인=//p' | sed 's/[[:space:]]*$//' \
    | { grep -x -e '대상미선언' -e '슬라이싱' -e '시각승인대기' || true; } | sed -n 1p
}

run_end_record() {
  [ "$RUN_END_ARMED" = "1" ] || return 0
  [ -n "${RUN_DIR:-}" ] && [ -n "${LEDGER:-}" ] && [ -d "$RUN_DIR" ] || return 0
  # Already ended — by the gate's own boundaries, the deadline park below, a
  # surface move, or an earlier call of this function. The first row decides.
  run_gate_call gate_end_token >/dev/null 2>&1 && return 0
  local cause=해당없음 ekind="" fp="" why cls p
  if [ -n "$RUN_END_HALT_STAGE" ]; then
    # The stage wrote its own classification. `freeze-mismatch`, an unreadable
    # record and a missing field all stay `해당없음`.
    p=$(halt_record_path "$RUN_END_HALT_STAGE")
    cls=$(sed -n 's/^\*\*분류\*\*:[[:space:]]*//p' "$p" 2>/dev/null | sed -n '1s/[[:space:]]*$//p')
    # A stage that waits on a precondition outside the run — another pull
    # request's merge, another repository's release — stopped on the world,
    # not on a defect of this plugin, and its end is not counted as one.
    case "$cls" in
      precondition-failed)
        if halt_step_is_external_wait "$p"; then cause=외부대기
        else cause=결함; fp="$(stage_kind_of "$RUN_END_HALT_STAGE")/$RUN_END_HALT_STAGE/$(run_plugin_pin_id)"
        fi ;;
      tool-unavailable)
        cause=결함
        fp="$(stage_kind_of "$RUN_END_HALT_STAGE")/$RUN_END_HALT_STAGE/$(run_plugin_pin_id)" ;;
      gate-unanswerable) cause=판단정지 ;;
    esac
    why="단계 정지 $RUN_END_HALT_STAGE — 분류 ${cls:-(읽지 못함)}"
  elif [ "$RUN_END_ALL_LANDED" = "1" ]; then
    ekind=완료
    why="계획된 슬라이스가 모두 착지했다"
  elif [ "$RUN_END_LOOP_DONE" = "1" ] && p=$(run_end_park_cause) && [ -n "$p" ]; then
    cause="$p"
    why="디스패치할 슬라이스 없이 끝났다 — 슬라이스 park 의 원인 $p"
  else
    why="주 루프가 분류된 종료 없이 반환했다"
  fi
  run_gate_call gate_end_run "주 루프 종료" "$why" "$cause" "$ekind" "$fp" >/dev/null 2>&1 \
    || warn "종료 행을 쓰지 못했다 — 재킥 원인 $cause"
  return 0
}

run_deadline_end() {
  # run_deadline_end <사유> — the first deadline park of the run also ends it.
  # The park rows and their recall commands stay as they were; what is new is
  # the end row, so the run carries `마감` instead of no token at all.
  [ -z "$RUN_DEADLINE_ENDED" ] || return 0
  RUN_DEADLINE_ENDED=1
  run_gate_call gate_end_run 마감 "$1" 마감 >/dev/null 2>&1 \
    || warn "마감 종료 행을 쓰지 못했다"
  return 0
}

# Record the radius an unknown apply outcome stops, and hold it so the walk can
# refuse the segments inside it. The radius is DECLARED — the driver cannot
# verify that it is the right one, which is exactly why it is a field a human
# fills rather than something inferred here.
RUN_HALTED=0
radius_park() {
  local seg="$1" radius="$2" d
  case "$radius" in
    '런')
      RUN_HALTED=1
      log "적용 불명 — 폭발 반경 '런', 이후 디스패치 중단" ;;
    '레포')
      seg_alias "$seg" > "$RUN_DIR/halted-repo.txt" 2>/dev/null || : > "$RUN_DIR/halted-repo.txt"
      log "적용 불명 — 폭발 반경 '레포', 같은 레포의 남은 세그먼트를 park" ;;
    *)
      # The radius is a slice list in the same spelling `선행` uses, so it gets
      # the same normalization — a radius written `슬라이스 SA, 슬라이스 SB` has
      # to name the same two segments the dependency guard would name.
      for d in $(dep_tokens "$radius"); do
        printf '%s\n' "$d" >> "$RUN_DIR/halted-segments.txt"
      done
      log "적용 불명 — 폭발 반경 '$radius'" ;;
  esac
}

# Is this segment inside a radius an earlier apply stopped?
in_halted_radius() {
  local seg="$1" hr
  [ "$RUN_HALTED" = "1" ] && return 0
  grep -qxF "$seg" "$RUN_DIR/halted-segments.txt" 2>/dev/null && return 0
  hr=$(cat "$RUN_DIR/halted-repo.txt" 2>/dev/null || printf '')
  [ -n "$hr" ] && [ "$hr" = "$(seg_alias "$seg" 2>/dev/null)" ] && return 0
  return 1
}

# Stacking happens only INSIDE one repository. A segment whose predecessor lives
# in another repo cannot branch from that predecessor's merge — there is no such
# commit in its repository — so the dependency buys ORDER and nothing more. The
# distinction is invisible in the plan (both are just `선행`) and it is the most
# likely place a first multi-repo run diverges from what the author pictured, so
# it is recorded rather than assumed understood.
cross_repo_deps() {
  # cross_repo_deps <segment> <선행> [<머지 순서>] — both kinds order the walk,
  # so a merge-order edge across repositories is recorded the same way.
  local seg="$1" deps mine d other
  deps=$(dep_tokens "$2")
  deps="${deps:+$deps }$(dep_tokens "${3:-}")"
  deps=${deps% }
  [ -n "$deps" ] || return 0
  mine=$(seg_alias "$seg") || return 0
  for d in $deps; do
    other=$(seg_alias "$d") || continue
    [ "$other" = "$mine" ] && continue
    log "$seg: 선행 $d 는 레포가 달라 쌓기가 아니라 순서만 보장된다 ($other -> $mine)"
    report_append "레포 간 선행" "$seg ← $d — 레포가 달라 커밋을 쌓지 않고 순서만 보장한다"
  done
  return 0
}

# An empty plan cell is written as `-`; see the note at the writer.
plan_cell() { local v="$1"; [ -n "$v" ] && printf '%s' "$v" || printf '-'; }
plan_uncell() { local v="$1"; [ "$v" = "-" ] && printf '' || printf '%s' "$v"; }

# `선행` is satisfied when every named slice is in this run's done list. The
# literal `없음` is a POSITIVE statement of independence; a missing line is not,
# which is why the field is required rather than optional.
#
# ONE NORMALIZATION FOR THREE CONSUMERS, AND IT MATCHES THE GATE'S. There were
# four readers of this field across the two files and no two of them agreed:
# each of the three here tested the WHOLE value against the null sentinels
# instead of testing each token, so `선행=없음,SA` was a real list to one and
# nothing to another; and the gate's own reader neither accepted `-` nor stripped
# the `슬라이스 ` prefix a design document writes, so one spelling of one
# dependency was one token on this side and two unknown ones on the side that
# decides whether the row may be written.
#
# The sentinel set below is `gate_dep_tokens`'s, character for character. That is
# the whole property: an agreement written twice is an agreement until someone
# edits one copy, so the two are marked as one pair rather than left to look
# coincidental.
dep_tokens() {
  # dep_tokens <선행 값> — the dependency ids as whitespace-separated tokens.
  local t out=""
  for t in $(printf '%s' "${1:-}" | tr ',' ' '); do
    case "$t" in ''|'-'|'없음'|'(없음)') continue ;; esac
    t=${t#슬라이스}
    case "$t" in ''|'-'|'없음'|'(없음)') continue ;; esac
    out="$out $t"
  done
  printf '%s' "${out# }"
}

deps_satisfied() {
  # deps_satisfied <선행> [<머지 순서>] — every token of either list is in this
  # run's done list. A plan written before the fifth column existed passes no
  # second argument and reads exactly as it did.
  #
  # A `for` over tokens rather than a `while read` down a pipe, and the shape is
  # load-bearing twice over: the old loop ran in a SUBSHELL, so it signalled
  # failure with `exit 1` and any other state it touched was lost; and `read`
  # returns non-zero on a final line with no newline, which silently skipped the
  # LAST dependency and made a one-element list satisfied vacuously.
  local d
  for d in $(dep_tokens "$1") $(dep_tokens "${2:-}"); do
    grep -qxF "$d" "$RUN_DIR/done.txt" 2>/dev/null || return 1
  done
  return 0
}

deps_unmet_desc() {
  # deps_unmet_desc <선행> <머지 순서> — the dependencies a park names, each
  # list under its kind, so the morning reader sees which kind held the slice.
  local p m out=""
  p=$(dep_tokens "$1"); m=$(dep_tokens "${2:-}")
  [ -z "$p" ] || out="구현 선행 $(printf '%s' "$p" | sed 's/ /, /g')"
  [ -z "$m" ] || out="${out:+$out · }머지 순서 $(printf '%s' "$m" | sed 's/ /, /g')"
  printf '%s' "${out:-없음}"
}

deps_unmet_ids() {
  # deps_unmet_ids <선행> <머지 순서> — the ids of either list not yet in this
  # run's done list, once each in first-named order and comma-joined: the
  # `미완 선행` field of a dependency park, read from the same tokens
  # `deps_unmet_desc` names so the field and the sentence cannot disagree.
  local d out=" "
  for d in $(dep_tokens "$1") $(dep_tokens "${2:-}"); do
    grep -qxF "$d" "$RUN_DIR/done.txt" 2>/dev/null && continue
    case "$out" in *" $d "*) continue ;; esac
    out="$out$d "
  done
  out="${out# }"; out="${out% }"
  printf '%s' "$out" | tr ' ' ','
}

# THE SLICES THAT OWN A DECLARATION DEFECT, one `<id>\t<defect>` line each in
# `decl-defects.tsv`, written by `plan_from_declaration` before any row. A
# defect one slice owns parks that slice and what reaches it, and the rest of
# the declaration is planned; the gate does the same with
# `gate_decl_defect_slices` and `gate_slice_reaches_any`.
decl_defect_of() {
  # decl_defect_of <segment> — the slice's first defect, or 1 when it has none.
  local v
  v=$(awk -F'\t' -v s="$1" '$1 == s { print $2; exit }' "$RUN_DIR/decl-defects.tsv" 2>/dev/null)
  [ -n "$v" ] || return 1
  printf '%s' "$v"
}

# THE KICKOFF'S COPY OF THE GATE'S TWO `선행` FLOORS, and the copy carries the
# same obligation `ledger_row`'s normalization does: a change made on one side
# and not the other splits them silently.
#
# The gate applies both floors on `act --kind segment`, and every `선행` value in
# a run reaches the ledger FIRST through the path below — kickoff writes the
# opening `segment` row for every planned id before the gate has ever seen the
# segment. So the one version of the field the dependency cone reads was the one
# version neither floor had looked at, and the deferral that left it that way
# named the ordering collision as its reason rather than hiding it.
#
# Both floors have to be write-time. `선행` is monotone, so a token naming a
# segment that does not exist is permanently required and permanently
# un-landable — and it surfaces much later as "the predecessor has not landed
# (상태=없음)", which sends the reader to look for a segment instead of at the
# spelling. A row that narrows an earlier one cannot be widened back at all.
#
# `머지 순서` TAKES THE SAME KNOWN-TOKEN FLOOR, and two more the gate applies:
# a token names a slice declared before its own block, and `선행 ∪ 머지 순서`
# only grows per segment — a token may move from the merge-order kind to the
# implementation kind and never back. A refusal one slice owns is printed with
# a leading `슬라이스 ` and parks that slice alone; a token naming nothing has
# no owner and parks the run, as it does for `선행`.
plan_dep_floor() {
  # plan_dep_floor — one line per refusal, nothing at all when the plan passes.
  # The universe is the plan's own ids PLUS the ids this run's ledger already
  # knows, which is what the gate's `known` set comes to on its side.
  local ids seg repo files deps morder cur prev d mo before=" " union pu
  ids=" $(cut -f1 "$RUN_DIR/plan.tsv" 2>/dev/null | tr '\n' ' ')$(run_segment_ids | tr '\n' ' ') "
  while IFS="$(printf '\t')" read -r seg repo files deps morder; do
    [ -n "$seg" ] || continue
    cur=$(dep_tokens "$(plan_uncell "$deps")")
    mo=$(dep_tokens "$(plan_uncell "${morder:-}")")
    for d in $cur; do
      case "$ids" in
        *" $d "*) : ;;
        *) printf '%s: 「선행」이 지목한 세그먼트가 이 계획에 없습니다: %s\n' "$seg" "$d" ;;
      esac
    done
    for d in $mo; do
      case "$ids" in
        *" $d "*) : ;;
        *) printf '%s: 「머지 순서」가 지목한 세그먼트가 이 계획에 없습니다: %s\n' "$seg" "$d"; continue ;;
      esac
      case "$before" in
        *" $d "*) : ;;
        *) printf '슬라이스 %s: 머지 순서 토큰이 뒤에 선언된 슬라이스를 가리킴 — 슬라이스 %s\n' "$seg" "$d" ;;
      esac
    done
    before="$before$seg "
    prev=$(dep_tokens "$(run_segment_field "$seg" '선행')")
    for d in $prev; do
      case " $cur " in
        *" $d "*) : ;;
        *) printf '%s: 「선행」은 세그먼트마다 단조롭습니다 — 앞선 행의 %s 가 이번 계획에 없습니다\n' "$seg" "$d" ;;
      esac
    done
    union=" $cur $mo "
    pu=$(dep_tokens "$(run_segment_field "$seg" '머지 순서')")
    for d in $pu; do
      case "$union" in
        *" $d "*) : ;;
        *) printf '슬라이스 %s: 「선행 ∪ 머지 순서」는 세그먼트마다 단조롭습니다 — 앞선 행의 %s 가 이번 계획에 없습니다\n' "$seg" "$d" ;;
      esac
    done
  done < "$RUN_DIR/plan.tsv"
}

plan_dep_floor_or_park() {
  # Called after `plan.tsv` is built and BEFORE the first `segment` row is
  # written, because writing is the harm the floors exist to prevent. A line one
  # slice owns goes to `decl-defects.tsv` and parks that slice in the walk; any
  # other line parks the run.
  local msgs own n line id
  msgs=$(plan_dep_floor)
  own=$(printf '%s\n' "$msgs" | { grep '^슬라이스 ' || true; })
  msgs=$(printf '%s\n' "$msgs" | { grep -v '^슬라이스 ' || true; })
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id=${line#슬라이스 }; id=${id%%:*}
    decl_defect_of "$id" >/dev/null || printf '%s\t%s\n' "$id" "${line#슬라이스 $id: }" >> "$RUN_DIR/decl-defects.tsv"
  done <<EOF
$own
EOF
  n=$(printf '%s\n' "$msgs" | grep -c . || true)
  if [ "${n:-0}" = "0" ]; then return 0; fi
  warn "$msgs"
  park "S3" run 무효화 "게이트 park" \
    "계획의 「선행」이 바닥을 넘지 못했다 (${n}건): $(printf '%s' "$msgs" | tr '\n' ' ')"
  return 1
}

decl_defects_record() {
  # decl_defects_record <doc> — the defects single slices own, into
  # `decl-defects.tsv`, one line per owning slice (its first defect).
  local line id
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    id=${line#슬라이스 }; id=${id%%:*}
    decl_defect_of "$id" >/dev/null && continue
    printf '%s\t%s\n' "$id" "${line#슬라이스 $id: }" >> "$RUN_DIR/decl-defects.tsv"
    warn "$line — 이 슬라이스와 그것에 걸린 슬라이스만 park 한다"
  done <<EOF
$(slicing_slice_defects "$1")
EOF
  return 0
}

# Shell-built plan from the declaration. No model in this path at all.
plan_from_declaration() {
  local doc="$1" declared derived id
  declared=$(slicing_body "$doc" | sed -n 's/^\*\*슬라이스 수\*\*: //p')
  derived=$(slicing_pr_count "$doc")
  # `슬라이스 수` is a checksum, so a mismatch means the declaration was
  # truncated or misnumbered — worth stopping for rather than guessing which
  # number was meant.
  if [ -n "$declared" ] && [ "$declared" != "$derived" ]; then
    park "S3" run 무효화 "게이트 park" "슬라이스 수 체크섬 불일치: 선언 ${declared} vs 파생 ${derived}"
    return 1
  fi
  ledger_row 'generation' "세대=$(generation_now)" "전체 sha256=$(whole_digest)" \
    "세그먼트 계획=$(slice_ids "$doc" | tr '\n' ',' | sed 's/,$//')" "segmentation=선언"
  : > "$RUN_DIR/plan.tsv"; : > "$RUN_DIR/done.txt"; : > "$RUN_DIR/skipped.txt"
  : > "$RUN_DIR/decl-defects.tsv"
  local _mo
  for id in $(slice_ids "$doc"); do
    _mo=$(slice_field "$doc" "$id" '머지 순서')
    [ -n "$(dep_tokens "$_mo")" ] || _mo=""
    # `-` for an absent value, never an empty column. Tab is an IFS WHITESPACE
    # character, so `IFS=tab read a b c d` collapses a run of tabs and every
    # field after an empty one shifts left by one — the declared files would be
    # read as the repo and the dependencies as the files. Measured: a two-file
    # segment came back with F=1 and its budget silently halved.
    #
    # THE FIFTH COLUMN IS `머지 순서`, `-` when the slice declares none — which
    # is every slice of a document written before the field existed. Every
    # `read` of this file names a fifth variable, so the column never joins the
    # dependency list.
    printf '%s\t%s\t%s\t%s\t%s\n' "$id" \
      "$(plan_cell "$(slice_field "$doc" "$id" '레포')")" \
      "$(plan_cell "$(slice_field "$doc" "$id" '선언 파일')")" \
      "$(plan_cell "$(slice_field "$doc" "$id" '선행')")" \
      "$(plan_cell "$_mo")" >> "$RUN_DIR/plan.tsv"
  done
  decl_defects_record "$doc"
  plan_dep_floor_or_park || return 1
  # A `P0잔존` SUCCESSOR KEEPS EVERY SLICE AN EARLIER RUN LANDED. Its document
  # may have been re-converged or designed again, and a slice that already
  # merged cannot be undone by planning around it: a landed id the new document
  # no longer declares — renamed or dropped — stops the run here, before any
  # slice is planned. Every other run plans as it always did.
  local _p0r=""
  [ "$(manifest_provenance_field '원인' 2>/dev/null)" != "P0잔존" ] || _p0r=1
  if [ -n "$_p0r" ]; then
    local _landed _lost="" _lid _ids
    _landed=$(run_gate_call gate_prior_landed_ids 2>/dev/null || true)
    _ids=" $(slice_ids "$doc" | tr '\n' ' ')"
    for _lid in $_landed; do
      case "$_ids" in *" $_lid "*) : ;; *) _lost="${_lost:+$_lost, }$_lid" ;; esac
    done
    if [ -n "$_lost" ]; then
      park "S3" run 무효화 "게이트 park" "앞 런이 착지시킨 슬라이스를 새 문서가 선언하지 않는다: $_lost"
      return 1
    fi
  fi
  for id in $(slice_ids "$doc"); do
    # A SLICE AN EARLIER RUN OF THIS DOCUMENT LANDED IS BROUGHT IN, NOT PLANNED.
    # The gate's import writes its terminal row, `done.txt` — emptied above —
    # gets the id back, and the main loop skips it. The planned row is NOT
    # written after it: the import reads the LAST segment row of an earlier
    # ledger, so a `계획됨` row behind the terminal one would hide the landing
    # from the run after this one. An import that fails to run plans the slice,
    # which redoes work rather than skipping work that did not land.
    #
    # A slice brought in at a pull request still open goes to `skipped.txt`
    # instead. The main loop skips it all the same, but `deps_satisfied` reads
    # `done.txt` alone, so a slice that depends on it parks exactly as it does
    # in the run that left the request open: every segment branches from the
    # base, and the request's work is not there.
    local _irc=0 _ikind=""
    _ikind=$(run_gate_call gate_import_self_landed act "$id") || _irc=$?
    case "$_irc/$_ikind" in
      0/착지)
         printf '%s\n' "$id" >> "$RUN_DIR/done.txt"
         log "착지 들여오기 — ${id} 는 이전 런이 착지시켜 이번 런에서 디스패치하지 않습니다"
         continue ;;
      0/건너뜀)
         printf '%s\n' "$id" >> "$RUN_DIR/skipped.txt"
         log "착지 들여오기 — ${id} 는 이전 런의 PR 이 아직 열려 있어 디스패치하지 않고, 이 슬라이스에 기대는 슬라이스도 그 PR 이 머지될 때까지 디스패치하지 않습니다"
         continue ;;
      # Landed before, and the declaration it was built to has since moved. A
      # `P0잔존` successor stops: the merged work stands under a slice the new
      # document declares differently. Every other run does the slice again.
      0/'선언 이동')
         if [ -n "$_p0r" ]; then
           park "S3" run 무효화 "게이트 park" "앞 런이 착지시킨 슬라이스 ${id} 의 선언이 새 문서에서 바뀌었다"
           return 1
         fi ;;
      0/*)
         warn "착지 들여오기가 처분을 알리지 않았습니다(「${_ikind}」) — ${id} 는 행이 들어왔으므로 디스패치하지 않고, 기대는 슬라이스도 디스패치하지 않습니다"
         printf '%s\n' "$id" >> "$RUN_DIR/skipped.txt"
         continue ;;
      1/*) : ;;
      *) warn "착지 들여오기 호출 실패(rc=${_irc}) — ${id} 는 계획대로 다시 합니다" ;;
    esac
    # SLICE → SEGMENT. The slice declaration is where a person writes the review
    # policy, and the segment row is the only carrier that reaches the gate — so
    # a declaration that stops at the document changes nothing. The field is
    # OMITTED when the slice declares none, because an empty field would be a row
    # asserting a value it does not hold, and absence on this row means
    # inheritance.
    local -a _segargs
    _segargs=( "id=$id" "상태=계획됨" \
      "선언 파일 집합=$(declared_field_for_row "$id" "$(slice_field "$doc" "$id" '선언 파일')")" \
      "레포=$(slice_field "$doc" "$id" '레포')" \
      "선행=$(slice_field "$doc" "$id" '선행')" \
      "절단점=$(slice_field "$doc" "$id" '절단점')" )
    local _rp
    # `머지 순서` the same way: omitted when it is `없음` or absent, which a
    # reader reads as `없음`, so a frozen document's planned rows are unchanged.
    _mo=$(slice_field "$doc" "$id" '머지 순서')
    [ -z "$(dep_tokens "$_mo")" ] || _segargs+=( "머지 순서=$_mo" )
    _rp=$(slice_field "$doc" "$id" '리뷰 정책')
    [ -n "$_rp" ] && _segargs+=( "리뷰 정책=$_rp" )
    _segargs+=( "선언 다이제스트=$(slice_decl_digest "$doc" "$id")" )
    # `강제 표면` from the declared files, as the gate's `--from-declaration`
    # stamps it — the same classifier, the same spelling.
    local -a _sdf=()
    local _sf
    while IFS= read -r _sf; do [ -z "$_sf" ] || _sdf+=("$_sf"); done <<<"$(slice_decl_files "$doc" "$id")"
    _segargs+=( "강제 표면=$(run_surface_stamp ${_sdf[@]+"${_sdf[@]}"})" )
    _segargs+=( "plan-binding-digest=$(binding_digest)" "워크트리=$(wt_path "$id")" )
    ledger_row 'segment' "${_segargs[@]}"
  done
  return 0
}

# Planner-built plan. This is the only path where the adoption flag has a job.
plan_via_planner() {
  local doc="$1" plan_out plan seg_mode adopted seg
  if ! plan_out=$(judgment_call segment-plan "$doc"); then
    park "S3" run 무효화 "게이트 park" "세그먼트 계획 판단 호출 실패"
    return 1
  fi
  plan=$(judgment_result "$plan_out")
  adopted=$(printf '%s' "$plan" | jq -r '.author_grouping_adopted // false')
  # THE GATE. It keys on the adoption flag, never on `segmentation` — that field
  # reported `ok` twice during a total-loss run, so it is uncorrelated with
  # failure, while the adoption flag is already a required boolean in the
  # shipped schema and refused an adversarial prose instruction to lie.
  if [ "${SLICING_GATED:-0}" = "1" ] && [ "$adopted" != "true" ]; then
    park "S3" run 무효화 "게이트 park" "선언은 있으나 필드가 불완전하고 계획기가 그것을 채택하지 않았다 (author_grouping_adopted=$adopted)"
    return 1
  fi
  if [ "${SLICING_GATED:-0}" = "1" ]; then
    # Adopted despite the incomplete fields: the two detectors disagree. Not a
    # silent proceed — it is recorded as an autonomous decision so the morning
    # audit sees which detector won and on what.
    ledger_row '자율 승인' "kind=citation" "결정=계획기의 채택을 수용" \
      "기각된 대안=선언 불완전을 이유로 park" "근거=author_grouping_adopted=true"
    report_append "탐지기 불일치" "선언 필드는 불완전한데 계획기가 채택했다 — 계획기 판정을 따르고 기록한다"
  fi
  seg_mode=$(printf '%s' "$plan" | jq -r '.segmentation // "low-confidence"')
  ledger_row 'generation' "세대=$(generation_now)" "전체 sha256=$(whole_digest)" \
    "세그먼트 계획=$(printf '%s' "$plan" | jq -c '.segments | map(.id)')" "segmentation=$seg_mode"
  : > "$RUN_DIR/plan.tsv"; : > "$RUN_DIR/done.txt"; : > "$RUN_DIR/skipped.txt"
  : > "$RUN_DIR/decl-defects.tsv"
  # THE PLANNER'S `depends_on` HAS NO KIND, so every edge is the implementation
  # kind and the merge-order column is `-`: guessing a kind would lower an edge
  # nobody declared lowerable.
  for seg in $(printf '%s' "$plan" | jq -r '.segments[].id'); do
    printf '%s\t%s\t%s\t%s\t%s\n' "$seg" "-" \
      "$(plan_cell "$(printf '%s' "$plan" | jq -r --arg s "$seg" '.segments[] | select(.id==$s) | .declared_files | join(", ")')")" \
      "$(plan_cell "$(printf '%s' "$plan" | jq -r --arg s "$seg" '.segments[] | select(.id==$s) | .depends_on | join(", ")')")" \
      "-" >> "$RUN_DIR/plan.tsv"
  done
  plan_dep_floor_or_park || return 1
  local -a _pdf
  local _pf
  for seg in $(printf '%s' "$plan" | jq -r '.segments[].id'); do
    # The planner does not classify (its prompt says so); the field is stamped
    # here from the files it declared, as on the slice path.
    _pdf=()
    while IFS= read -r _pf; do [ -z "$_pf" ] || _pdf+=("$_pf"); done \
      <<<"$(printf '%s' "$plan" | jq -r --arg s "$seg" '.segments[] | select(.id==$s) | .declared_files[]? | strings')"
    ledger_row 'segment' "id=$seg" "상태=계획됨" \
      "선언 파일 집합=$(declared_field_for_row "$seg" "$(printf '%s' "$plan" | jq -r --arg s "$seg" '.segments[] | select(.id==$s) | .declared_files | join(", ")')")" \
      "강제 표면=$(run_surface_stamp ${_pdf[@]+"${_pdf[@]}"})" \
      "plan-binding-digest=$(binding_digest)" "워크트리=$(wt_path "$seg")"
  done
  return 0
}


# ---------------------------------------------------------------------------
# Entry
#
# `CC_ORCH_SOURCE_ONLY=1` loads the definitions above and stops. It exists for
# the test harness, which exercises the predicates and guards directly: a
# driver whose only entry point is "run a whole pipeline" can be tested only by
# running one, and the parts most worth testing — the teardown guard, the
# termination table, the backoff cap — are exactly the ones a full run does not
# reach on the happy path.
# ---------------------------------------------------------------------------
if [ "${CC_ORCH_SOURCE_ONLY:-0}" = "1" ]; then
  return 0 2>/dev/null || exit 0
fi

# The arguments as given, for `run_hop_or_die` to hand to the pinned copy
# unchanged. The loop below consumes them.
RUN_HOP_ARGV=("$@")

run_hop_or_die() {
  # run_hop_or_die <run-id> — `exec` into that run's pinned copy of this file if
  # there is one. Returns only when there is nothing to hop into.
  #
  # THE DRIVER HOPS FOR THE SAME REASON THE GATE DOES. The pin may be taken from
  # `origin/<base>` rather than from the checkout this file was started from,
  # and the timer-driven dispatch pins first and starts the driver second. A
  # driver left in the checkout then ran one version while the gate enforced
  # another, and launched `$ORCH_DIR/stage-wrapper.sh` from the checkout at every
  # stage — so a second run fast-forwarding that checkout mid-run handed this
  # run's remaining stages a wrapper from neither version. Inside the copy
  # `ORCH_DIR` is the copy, and every file the driver starts comes with it.
  #
  # The refusals are `pin_hop_target`'s and mean what they mean for the gate.
  local rd t rc=0
  rd=$(rundir_of_run_id "$1") || die "the run id carries a path component: $1"
  # shellcheck source=/dev/null
  . "$ORCH_DIR/pin.sh"
  t=$(pin_hop_target "$rd" "$ORCH_DIR") || rc=$?
  case "$rc" in
    0) [ -f "$t/run.sh" ] || die "the pinned copy has no run.sh: $t"
       exec "${BASH:-/bin/bash}" "$t/run.sh" ${RUN_HOP_ARGV[@]+"${RUN_HOP_ARGV[@]}"} ;;
    2) die "plugin-pin is present but the copy is not: $rd/plugin-pin — recovery: rm \"$rd/plugin-pin\"" ;;
    3) die "plugin-pin points at something that is not this run's copy: $rd/plugin-pin — it is not a pin this run published, so nothing is executed" ;;
  esac
  return 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --manifest)   MANIFEST="$2"; shift 2 ;;
    --doc)        DOC="$2"; shift 2 ;;
    --run-id)     RUN_ID="$2"; shift 2 ;;
    --replan)     REPLAN=1; shift ;;
    --preflight)  PREFLIGHT=1; shift ;;
    --self-check) self_check; exit $? ;;
    *) echo "run.sh: unknown argument '$1'" >&2; exit 2 ;;
  esac
done

# Entry-time platform gate. It sits BEFORE any argument is honoured and before
# any state is touched, because the point of refusing is that nothing partial
# happens. `--self-check` is deliberately upstream of this line: it is the
# diagnostic that reports which branch the seam picked, so it has to run on the
# arm that is being refused.
platform_supported || platform_refuse || exit $?

# `--preflight` checks a frozen manifest and nothing else, so without one it is
# the same invocation error as naming neither input — never a `--doc` run.
if [ "$PREFLIGHT" = 1 ] && [ -z "$MANIFEST" ]; then
  echo "run.sh: --preflight requires --manifest <abs-path>" >&2
  exit 2
fi

# A run is about a MANIFEST. `--doc` remains accepted as the degenerate case —
# one document, one target — because absorbing it costs one branch here and
# keeps a document-only invocation working without a second schema anywhere
# else. What is no longer true is that a document is REQUIRED: a run anchored on
# a pull request, a branch, or a bare intent has no document to name.
if [ -n "$MANIFEST" ]; then
  # ABSOLUTE FIRST. The driver hands this value to every stage it dispatches and
  # each of those passes it back to the gate, where the manifest write guard
  # compares against it — so a relative or oddly spelled path here becomes a
  # guard that is looking for a string nothing will match. Normalized only when
  # the directory exists, for the same reason the gate normalizes conditionally:
  # a failed `cd` would yield a path naming nothing, and the existence check on
  # the next line is the honest place for that to be reported.
  if [ -d "$(dirname "$MANIFEST")" ]; then
    MANIFEST="$(cd "$(dirname "$MANIFEST")" && pwd)/$(basename "$MANIFEST")"
  fi
  [ -f "$MANIFEST" ] || { echo "run.sh: manifest not found: $MANIFEST" >&2; exit 2; }
  # Before anything else reads the manifest, as the gate's own hop is: the
  # checks below are the copy's to run.
  run_hop_rid=$(manifest_hdr_field 'run-id' 2>/dev/null) || run_hop_rid=""
  [ -z "$run_hop_rid" ] || run_hop_or_die "$run_hop_rid"
  # `check_manifest` sets `RUN_ID` from the header, so the one the caller passed
  # is read first.
  run_cli_rid="$RUN_ID"
  check_manifest
  # KICKOFF ONLY. The gate re-enters `check_manifest` on every act; this one runs
  # once, where a refusal can still be acted on. The disposition check is not
  # made on a resume: a run that already started may already have acted.
  if clause_disposition_due "$PREFLIGHT" "$run_cli_rid"; then
    clause_disposition_check
  fi
  check_base_branches
  check_local_only_cutpoints
  [ "$PREFLIGHT" = 1 ] && exit 0
  derive_paths_from_manifest
elif [ -n "$DOC" ]; then
  [ -f "$DOC" ] || { echo "run.sh: design document not found: $DOC" >&2; exit 2; }
  derive_paths
  [ -n "$RUN_ID" ] || RUN_ID=$(grant_blocks | tail -1)
  [ -n "$RUN_ID" ] || { echo "run.sh: --run-id is required when the grant has no block" >&2; exit 2; }
  run_hop_or_die "$RUN_ID"
else
  echo "run.sh: --manifest <abs-path> (or --doc <abs-path> for the degenerate case) is required" >&2
  exit 2
fi

rundir_init

# The fixed-graph mark. This driver has no path for the CI values of `다음`: its
# merge step parks a failed check and asserts `머지` right before the merge, so
# `run_ci_layer` reads this file and keeps the CI layer off a run it drives. Only
# this main path writes it — a gate or tool that sources this file with
# `CC_ORCH_SOURCE_ONLY=1` stops above — so a run the routing shift drives never
# carries it. Its content is not read; an existing mark stays as it is.
[ -e "$RUN_DIR/fixed-graph" ] || { : > "$RUN_DIR/fixed-graph"; } 2>/dev/null || :

# BEFORE THE EXIT TRAP AND THE LEDGER: a hotfix plan on an unrouted run does not
# start at all, so it leaves no end row and no ledger behind.
hotfix_refusal=$(hotfix_routing_check) || die "$hotfix_refusal"

# THE RESIDUAL REPORT SITS ON THE EXIT PATH, not only on the walk's tail. A run
# that stopped at a `die`, a signal or the cycle budget wrote its `done` file and
# then never forwarded it, so the questions left open — and the termination
# clauses each of them holds — vanished from the morning report exactly on the
# nights something went wrong. Installed after the run directory exists, because
# there is nothing to forward before that.
#
# THE END ROW GOES FIRST, so the `done` it writes is there for the residual line
# to forward. It is armed only once the walk starts: a run refused before its
# ledger exists has nothing to end.
trap 'run_end_record || true; report_run_residual || true' EXIT

check_grant
# BEFORE `ledger_init`, because that call is what makes this run's heading exist
# — after it, "did this ledger have an anchor of its own?" is unanswerable and
# every ledger looks block-disciplined.
ledger_scope_resolve
ledger_init
# AFTER `ledger_init`, because under the block form the block this reads is the
# one that call creates, and BEFORE anything is dispatched or planned — a
# refusal is worth having only while nothing partial has happened yet.
check_inflight
notify_probe
main_loop
notify_cleanup
