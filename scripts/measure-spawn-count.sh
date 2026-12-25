#!/usr/bin/env bash
# Measure how many processes the resident orchestrator scripts spawn per unit
# of work, and count the exec sites in their source that no PATH stub can see.
#
# THE METRIC IS A PROCESS COUNT, NOT A DURATION, for the reason
# `measure-gate-cost.sh` gives: a count is a function of the input, so a slice's
# effect is an integer rather than a percentage with an error bar. This tool
# widens that apparatus from the gate's read paths to the units of resident
# work, one spec each (U1 … U22): one full watch pass, a minute of the quiet
# watcher with its two companions, one checks pass, four feed cycles, one
# status-line draw, one run-pane draw, one PreToolUse hook call that ends on
# allow, one gate `exec` from a stage, the status line's and the pane's fast
# paths, one gate `snapshot` and one gate `act --kind segment` in the `exec`
# unit's world, the observer's fact computation of the status line and of the
# pane, the focus helper's `exec-arg` and `prime`, the supervisor's wait loop
# up to its first and up to its second sleep, one watch pass of a run that
# is waiting out an account move, one detached clause execution (`gate.sh
# clause-run`), and one turn each of the three waits that poll a live stage
# with a sleep: the re-kickoff's `await`, the gate's `wait` and the relay's
# wait between two shifts.
#
# HOW A PROCESS IS COUNTED. Two recorders write one log:
#
#   - A directory of counting stubs goes on PATH first. Each stub appends
#     `<pid> exec <name> ppid=<ppid>` and execs the real binary, whose absolute
#     path the tool resolved before putting the stubs on PATH, so an external
#     command run by name costs the pid it would have cost anyway. The line
#     carries ` self` when the stub's pid equals the inherited `CC_SPAWN_SELF`,
#     and the stub exports its own pid as `CC_SPAWN_SELF` before it execs, so a
#     counted stub process that execs again in place (`bash -c 'cmd'`, a
#     script ending in `exec …`) marks the next stub line too.
#     `run.sh` puts the system directories in front of PATH when it is sourced
#     (the gate sources it), which would hide the stubs from every command after
#     that line; the DEBUG trap below puts the stub directory back in front
#     before each command, so the stubs stay first however a target edits PATH.
#   - A `BASH_ENV` file turns on `set -T` and a DEBUG trap. On the first command
#     a subshell runs, the trap records that subshell's pid with
#     `$(/bin/sh -c "/bin/ps -o ppid= -p \$PPID")` — the pid of the shell that
#     ran the trap, not of the trap's own command substitution — together with
#     `${FUNCNAME[*]}`, and exports that pid as `CC_SPAWN_SELF`. Every bash the
#     unit starts reads the same file, so a script that runs another script is
#     traced too.
#
# The count is the number of subshell entry lines plus the number of stub lines
# without the ` self` mark. A subshell that execs an external command in place
# keeps its pid and was already counted at its entry, so `$(sed …)` is one
# process, not two. The inherited `CC_SPAWN_SELF` is always the value the
# process itself or a living ancestor exported, so a pid the kernel reuses
# during a measurement is never folded into another process the way a count of
# distinct pids folds it: measured, two runs of one unit wrote the same 709
# entry lines and 614 stub lines and yet 1300 and 1297 distinct pids, over a pid
# range that wrapped. The distinct pid count is still reported, as
# `<unit>.distinct`, for diagnosis only. The main shell of each unit is started
# through the real bash, not the stub, and is not counted; a command run by
# absolute path from a traced shell is not counted either, which is what the
# static count below is for.
#
# NOR IS A PIPELINE ELEMENT WHOSE FIRST WORD IS A BUILTIN — the `printf` of
# `printf '%s' "$input" | jq …`, or the `read` of a last element `… | read -r v`.
# bash 3.2 runs that element's DEBUG trap in the parent and then forks, the trap
# does not run in the child, and a builtin execs nothing, so the child leaves
# no line. An element that is a function or a compound command (`while`, `{ }`,
# `( )`) is counted: its trap runs in the child with `BASH_SUBSHELL` at 1. No
# instrument counts the builtin element, because the trap that does run, in the
# parent, cannot tell a builtin in a pipeline from one standing alone; the
# static count reports those sites instead, and `--calibrate` measures one line
# of each kind (`calibrate.pipeline-builtin` counts 1, for two processes, and
# `calibrate.pipeline-function` counts 2) so the omission is held to what this
# paragraph says.
#
# ATTRIBUTION. For each command whose first word (after `exec`, `command` and
# assignment words) is a stub name that `type -t` reports as `file`, the trap
# writes `<pid> call <name> <FUNCNAME…>`. An assignment word that holds a
# command substitution ends the scan with no call line: `me=$(exec sh -c …)`
# runs `sh` in the substitution's own subshell, whose trap writes that call,
# and the word after the parent's `me=$(exec` is no command of the parent's.
# So does one whose quoted value does not close within the word: `BASH_COMMAND`
# is split at whitespace, and the `sh` of `A='bash sh zsh'` is text, not a
# command. A command after such an assignment writes no call line, and its
# stub line is then counted as unattributed rather than paired. A stub line pairs with the oldest
# unpaired call line of the same name whose pid is the stub's pid or its parent;
# a stub line with no partner — a command run by a tool such as `xargs`, or by a
# shell the trap did not see — is reported as `<unit>.unattributed`. `type -t`
# only runs for stub names, because no other first word can produce a stub line,
# and its answer is read back through a per-process file rather than a command
# substitution, which would fork inside the trap. Every command in the trap
# that can fail is followed by `|| :`, because a target running under `set -e`
# (the gate does) exits on a failing command inside its DEBUG trap.
#
# THE STATIC COUNT is host independent. For each of the ten target scripts it
# extracts every word in command position with a small shell tokenizer (quoted
# text, comments and here-document bodies are not commands; `case` patterns,
# arithmetic, `[[ … ]]`, `for` word lists and redirection targets are skipped;
# command substitutions, process substitutions and subshells are commands), and
# reports:
#
#   abspath.<script>   — exec sites the stubs cannot see. The rule: skip `exec`,
#                        `command` and assignment words; the site counts when
#                        the next word starts with `/`, or is a default-value
#                        parameter expansion whose default starts with `/`
#                        (`"${BASH:-/bin/bash}"`). An `exec` site counts.
#   outside.<script>   — names run through PATH that `runs/spec/stubs` does not
#                        list: not a builtin, not a keyword, not a function any
#                        orchestrator or hook file defines. Wrappers (`env`,
#                        `nohup`, `nice`, `timeout`, `xargs`, `sudo`) count, and
#                        so does the command they wrap.
#   pathrewrite.<script> — the lines that assign `PATH`, `none` when there is
#                        none.
#   pipeline.<script>  — pipeline elements the run count misses: in a pipeline
#                        of two or more elements joined by `|` or `|&`, each
#                        simple command element whose first word, read by the
#                        `abspath` rule, is one of the builtins below. An element
#                        that is a subshell, an arithmetic command, a compound
#                        command ending in `}`, `done`, `fi` or `esac`, or one
#                        opened by `while`, `until`, `if`, `case`, `for`,
#                        `select`, `{` or `[[` right after a `|`, is not one.
#
# The builtins are those of bash 3.2, the bash the targets run on, fixed here
# rather than asked of the host's bash, so the static count is the same on the
# Linux CI's bash. The code reads them from these lines, and the `outside`
# count uses the same list:
#
#   builtins: . : [ alias bg bind break builtin caller cd command compgen
#   builtins: complete continue declare dirs disown echo enable eval
#   builtins: exec exit export false fc fg getopts hash help history jobs kill
#   builtins: let local logout popd printf pushd pwd read readonly return set
#   builtins: shift shopt source suspend test times trap true type typeset
#   builtins: ulimit umask unalias unset wait
#
# UNITS ARE DRIVEN BY SPEC FILES, `tests/fixtures/measure-spawn-count/runs/spec/U1`
# … `U22`, three tab-separated columns `kind key value`:
#
#   env      NAME VALUE      exported for the unit; `@UNSET@` unsets it. Every
#                            inherited variable but PATH, HOME, TMPDIR, USER,
#                            LOGNAME and SHELL is unset first, and HOME is
#                            set to the copy root's `home` before the rows
#                            apply, so no setting file of the measuring
#                            host's HOME reaches a count.
#   fixture  VERB ARGS       prepares the copy root before the window opens:
#                            `copy <dir> <dest>` copies `runs/<dir>`; `chain
#                            <ledger> <run-id>` fills the `prev=@PREV@` chain;
#                            `mkdir <dir>` and `chmod <file>` (executable) make
#                            what git does not carry;
#                            `live <prefix>` starts a stand-in stage process and
#                            writes `<prefix>.pid` and `.start`; `git <dir>`
#                            makes a repository of a copied directory; `manifest
#                            <file>` fills a run manifest's digests; `snapshot
#                            <file>` asks the gate for the snapshot digest;
#                            `gate <args>` runs one gate call as the router, to
#                            put the ledger rows the measured call needs;
#                            `append <ledger> <file> <run-id>` appends the rows
#                            of `runs/<file>` to a ledger, each `prev=@PREV@`
#                            chained from the ledger's last row (from the run's
#                            heading when it has none);
#                            `stdin <file>` and `cwd <dir>` set the unit's input
#                            and working directory;
#                            `clause <id> <round> <worktree>` prepares one
#                            detached clause execution the way the gate's
#                            dispatch half leaves it for `clause-run`: under
#                            `clause-exec/` of the run directory of the
#                            worktree's single ledger, the launch token
#                            `m-<id>-<round>` in `<id>#<round>.launch`, the argv
#                            `true` NUL-ended in `.argv` and a `.mark`; the
#                            ledger's `종료 절 분리 시작` row carrying that token,
#                            the argv's digest, the worktree's HEAD and the
#                            alias whose `메인 워크트리` is the worktree in the
#                            last `fixture manifest` file; and the execution
#                            tree registered as a worktree at
#                            `<worktree>-run-<run-id>-cx-<id>-<round>`. It is
#                            made afresh for each measurement.
#   runs-twin live RUN N     `<run-dir> <n> [index <file>]`. A unit with this
#                            row is measured once more with <n> further runs
#                            beside <run-dir> (`<run-dir>-x1` …), made at the
#                            row's place in the fixture order: each a copy of
#                            <run-dir> as it stands there, its `ledger-path`
#                            pointed at its own copy, its stand-in stages
#                            (`<name>.pid` with `.start`, and `S1` at least)
#                            started afresh as `fixture live` starts them, and
#                            a `watch.heartbeat`. With `index <file>`, each
#                            added run's id is appended to that session index.
#                            The row puts the runs where the unit's target
#                            looks for runs: in the session index for the
#                            status line and the pane, beside the run
#                            directory it is handed for the others. Its
#                            values are printed as `<U>.runs=` and
#                            `<U>.runs.<key>=`. `--no-runs-twin` skips it.
#   minus    KIND ARGS       `sleep-cycles <n> arg <v> limit <s>` or
#                            `stub-count <name> <n>`, the forms of `stop`. A
#                            unit with this row is measured a second time with
#                            the row's stop in place of its own, and every
#                            value it prints is
#                            the first measurement less the second: a unit
#                            stopped at its second cycle less the same unit
#                            stopped at its first is the cost of one turn of
#                            its loop. The two are printed as `<U>.minuend=`
#                            and `<U>.subtrahend=` besides.
#   twin     inflate ARGS    `<glob> <bytes> <run-id> [stage-result <kind>
#                            <log-dir> <ms>]`. A unit with this row is measured
#                            twice: first with the row skipped, then with every
#                            ledger the glob names grown, at the row's place in
#                            the fixture order, to at least <bytes> bytes by
#                            appended rows chained as `append` chains them. The
#                            rows are `자율 승인` rows by default. With
#                            `stage-result`, they are `stage-result` rows of
#                            <kind> that ended `정상 완료`, each with its own
#                            `파견 id`, `실행 버전=1` and session id, and each
#                            gets the stream record the expected-duration
#                            reading joins it to: `<log-dir>/<id>#1.json`
#                            holding one result line with that session id and
#                            `duration_ms` <ms>. The second measurement's values
#                            are printed as `<U>.large=` and `<U>.large.<key>=`.
#                            `--small-only` skips it.
#   mtime    PATH SECONDS    sets the file's mtime to the unit's start plus
#                            SECONDS.
#   argv     LABEL WORD      one argument of the process LABEL, in order.
#   stop     KIND ARGS       `exit`; `stub-count <name> <n>`; `sleep-cycles <n>
#                            arg <v> limit <s>`, which ends the measurement on
#                            the stub `sleep`'s <n>th call whose arguments are
#                            exactly <v> and fails it when it takes longer than
#                            <s> seconds. `each` measures every argv label on
#                            its own, from a fresh copy root, and sums them.
#                            `rewrite <path> [<label>…]` rewrites the file as a
#                            fresh `quiet <epoch>` line every second, only while
#                            a listed label runs when labels are given. After
#                            it, `expect <label> <text>` checks an output,
#                            `file-has <path> <text>` a file, and `no-file
#                            <path>` that a file was not written.
#
# THE QUIET HOUR IS COUNTED IN CYCLES, NOT IN SECONDS. Each resident script
# ends its cycle with one `sleep "$INTERVAL"`; under `sleep-cycles` the stub
# `sleep` counts the calls whose argument is the interval, returns at once for
# all but the last, and on the last records its line and does not return. The
# count is cut at that line, so a unit holds exactly <n> cycles whatever the
# host's speed, and the interval stays the production value, so every threshold
# derived from it is the production one.
#
# Values may carry `@ROOT@` (the copy root), `@REPO@`, `@ORCH@`, `@HOOKS@`,
# `@EMPTY@` (a fresh empty directory), `@NOW@` (the unit's start epoch) and
# `@H@` (the digest `snapshot` obtained). The tool chooses fixtures only through
# `fixture copy`; it never lists `runs/` to choose one. Each measurement copies into a fresh
# `mktemp -d` root holding nothing else, so no sibling run is visible.
#
# Usage:
#   bash scripts/measure-spawn-count.sh                 static counts and every unit
#   bash scripts/measure-spawn-count.sh --unit U3       one unit
#   bash scripts/measure-spawn-count.sh --unit U16 --small-only
#                                                      one unit, without its twin
#   bash scripts/measure-spawn-count.sh --unit U8 --no-runs-twin
#                                                      one unit, without its
#                                                      run-count twin
#   bash scripts/measure-spawn-count.sh --attribute U8  one unit's count by source
#                                                      file and innermost function
#   bash scripts/measure-spawn-count.sh --attribute-runs U5
#                                                      the same split of the
#                                                      unit's run-count twin
#                                                      measurement, the runs its
#                                                      `runs-twin` row adds in
#                                                      place
#   bash scripts/measure-spawn-count.sh --attribution   rewrite attribution.tsv from
#                                                      every unit a bound lowers
#   bash scripts/measure-spawn-count.sh --static       static counts only
#   bash scripts/measure-spawn-count.sh --names         every PATH name the targets run
#   bash scripts/measure-spawn-count.sh --pipeline F    the `pipeline` count of one file
#   bash scripts/measure-spawn-count.sh --calibrate     the six-process calibration
#                                                      and the two pipeline lines
#   bash scripts/measure-spawn-count.sh --cond          the seven measuring conditions
#   bash scripts/measure-spawn-count.sh --baseline      the baseline table on stdout
#   bash scripts/measure-spawn-count.sh --reproduce     re-measure and compare with
#                                                      baseline.tsv byte for byte
#
# Exit codes:
#   0  measured (for --reproduce: identical to baseline.tsv)
#   1  --reproduce measured something different from baseline.tsv
#   2  usage error, a unit that did not run as its spec says, a measurement
#      longer than its spec's wall-clock limit, a fixture changed by measuring,
#      or a fixture file git ignores (one no commit carries)
set -uo pipefail

die2() { printf 'measure-spawn-count: %s\n' "$1" >&2; exit 2; }

REPO=$(cd "$(dirname "$0")/.." && pwd -P)
FIXD="$REPO/tests/fixtures/measure-spawn-count"
RUNS="$FIXD/runs"
SPECD="$RUNS/spec"
BASELINE="$FIXD/baseline.tsv"
ATTRIBUTION="$FIXD/attribution.tsv"
ORCH="$REPO/plugins/cc-cmds/orchestrator"
HOOKS="$REPO/plugins/cc-cmds/hooks"
UNITS="U1 U2 U3 U4 U5 U6 U7 U8 U9 U10 U11 U12 U13 U14 U15 U16 U17 U18 U19 U20 U21 U22"
# Specs measured only when `--unit` names them: no bound, no baseline row and
# no part of the `spec` condition. `U21-fifo` is one turn of `gate.sh wait` on
# the observer's wake FIFO, the branch U21 leaves out; it waits the FIFO's
# timeout on the wall clock, about thirty seconds a turn. Its `ps` calls are
# counted to find the turns: the gate's prelude makes one (the lost-dispatch
# settle), and every turn makes one at its start, when it asks whether the
# stage is still live; so the fourth less the third is the whole second turn,
# one turn without the first turn's heartbeat line. `runs-control` is the run-count
# twin's positive control: a script that runs `cat` once for each run its
# session index lists, so its twin must count three more than its own
# measurement — a twin that put its runs where no reader looks would count the
# same, and the suite fails it.
EXTRA_UNITS="U21-fifo runs-control"
TARGETS="plugins/cc-cmds/orchestrator/watch.sh
plugins/cc-cmds/orchestrator/checks.sh
plugins/cc-cmds/orchestrator/feed.sh
plugins/cc-cmds/orchestrator/statusline.sh
plugins/cc-cmds/orchestrator/run-pane.sh
plugins/cc-cmds/orchestrator/gate.sh
plugins/cc-cmds/hooks/gate-pretool.sh
plugins/cc-cmds/orchestrator/liveness.sh
plugins/cc-cmds/orchestrator/notify-focus.sh
plugins/cc-cmds/orchestrator/rekick.sh"
# The builtins of bash 3.2, read from the `builtins:` lines of the head comment
# so the list the comment states is the list the code uses. The targets pass
# the portability lint, so no builtin that only later versions have appears in
# them.
BUILTINS=" $(sed -n 's/^#   builtins: //p' "$0" | tr '\n' ' ')"
case "$BUILTINS" in *" printf "*" wait "*) ;; *) die2 "머리 주석에서 빌트인 목록을 읽지 못했습니다" ;; esac
UNIT_TIMEOUT=900

MODE=all ONE="" SMALL_ONLY=0 NO_RUNS_TWIN=0 RUNS_ONLY=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --unit) [ "$#" -ge 2 ] || die2 "--unit 에 단위가 없습니다"; MODE=unit; ONE=$2; shift 2 ;;
    --attribute) [ "$#" -ge 2 ] || die2 "--attribute 에 단위가 없습니다"; MODE=attribute; ONE=$2; shift 2 ;;
    --attribute-runs) [ "$#" -ge 2 ] || die2 "--attribute-runs 에 단위가 없습니다"; MODE=attribute; ONE=$2; RUNS_ONLY=1; shift 2 ;;
    --attribution) MODE=attribution; shift ;;
    --small-only) SMALL_ONLY=1; shift ;;
    --no-runs-twin) NO_RUNS_TWIN=1; shift ;;
    --static) MODE=static; shift ;;
    --names) MODE=names; shift ;;
    --extract) [ "$#" -ge 2 ] || die2 "--extract 에 파일이 없습니다"; MODE=extract; ONE=$2; shift 2 ;;
    --pipeline) [ "$#" -ge 2 ] || die2 "--pipeline 에 파일이 없습니다"; MODE=pipeline; ONE=$2; shift 2 ;;
    --calibrate) MODE=calibrate; shift ;;
    --cond) MODE=cond; shift ;;
    --baseline) MODE=baseline; shift ;;
    --reproduce) MODE=reproduce; shift ;;
    -h|--help) sed -n '2,/^set -uo/p' "$0" | sed '$d'; exit 0 ;;
    *) die2 "알 수 없는 인자: $1" ;;
  esac
done
if [ "$MODE" = unit ] || [ "$MODE" = attribute ]; then
  case " $UNITS $EXTRA_UNITS " in *" $ONE "*) ;; *) die2 "알 수 없는 단위: $ONE" ;; esac
fi

REAL_BASH=$(type -P bash) || die2 "bash 를 PATH 에서 찾지 못했습니다"
ORIG_PATH=$PATH
# THE PATH A STUB'S REAL BINARY IS RESOLVED ON leaves out every directory whose
# name ends in `.shim`. The test tree and `make check-push` put such a directory
# first on PATH for each test item, holding `git` and `cp` watch shims that note
# the calls reaching the checkout and then exec the real command. The shims are
# bash scripts, so this tool's `BASH_ENV` traced them and counted their own
# subshells as the unit's processes: measured, U8 read 1199 by hand and 1215 and
# 1221 inside check-push on the same tree. Skipping them counts the command the
# unit runs, and the watch loses nothing it needs: a stub runs in the unit's
# scratch copy, never in the checkout. Everything else this tool runs, and the
# unit's own PATH, keeps ORIG_PATH.
#
# A VERSION MANAGER'S SHIMS ARE SKIPPED FIRST, by the directory name `shims`:
# pyenv and goenv keep theirs in `<root>/shims`, asdf names its directory
# `shims` too, and rbenv and jenv do the same. A shim such as pyenv's
# `python3` is a bash script that hands over to the manager's `exec`, so a stub
# that resolved to it counted the shim's and the manager's subshells as the
# unit's: measured, U2 read more than its bound with pyenv's shims on PATH.
# The name, not the manager or the shim's bytes,
# decides, so every manager laid out this way is covered. STUB_FIRST_PATH
# leaves out both kinds of directory and is asked first; a name found only
# behind a shim falls back to STUB_REAL_PATH, so the stub still exists and the
# unit still measures, and `script_stubs` below reports it as a condition.
STUB_REAL_PATH="" STUB_FIRST_PATH=""
_ifs=$IFS; IFS=:
for _p in $ORIG_PATH; do
  case "$_p" in *.shim|*.shim/) continue ;; esac
  STUB_REAL_PATH="${STUB_REAL_PATH:+$STUB_REAL_PATH:}$_p"
  case "$_p" in */shims|*/shims/|shims|shims/) continue ;; esac
  STUB_FIRST_PATH="${STUB_FIRST_PATH:+$STUB_FIRST_PATH:}$_p"
done
IFS=$_ifs; unset _ifs _p

# stub_real <name> — the absolute path a stub of <name> execs: found on
# STUB_FIRST_PATH, else on STUB_REAL_PATH; fails when neither has it.
stub_real() {
  PATH=$STUB_FIRST_PATH type -P "$1" || PATH=$STUB_REAL_PATH type -P "$1"
}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-measure-spawn.XXXXXX") || die2 "mktemp 실패"
WORK=$(cd "$WORK" && pwd -P)
# `CC_MEASURE_SPAWN_KEEP` keeps the scratch directory (copies, logs, outputs)
# for reading after a failed unit, and names it on stderr.
if [ -n "${CC_MEASURE_SPAWN_KEEP:-}" ]; then
  printf 'measure-spawn-count: 작업 디렉터리를 남깁니다 — %s\n' "$WORK" >&2
else
  trap 'rm -rf "$WORK"' EXIT
fi

sha256() { shasum -a 256 | cut -d' ' -f1; }

# ---------------------------------------------------------------------------
# Fingerprints and measuring conditions
# ---------------------------------------------------------------------------

# fixture_bytes [all] — every committed fixture file under runs/, as its
# repo-relative path followed by its bytes, in path order. Without `all` the
# spec directory is left out, which is the `fixture` condition.
fixture_bytes() {
  local f rel
  ( cd "$REPO" && find tests/fixtures/measure-spawn-count/runs -type f ) | LC_ALL=C sort |
    while IFS= read -r rel; do
      if [ "${1:-}" != all ]; then
        case "$rel" in tests/fixtures/measure-spawn-count/runs/spec/*) continue ;; esac
      fi
      f="$REPO/$rel"
      printf '%s\n' "$rel"
      cat "$f"
    done
}

# shebang_is_bash <first line> — whether a file whose first line this is runs
# under bash: it starts with `#!`, and the interpreter's last path element is
# `bash`, the interpreter being the first word, or, when that word's last path
# element is `env`, the next word that does not start with `-`. Only bash reads
# the `BASH_ENV` the units run with, so only a bash script is traced and adds
# its own subshells to a count; a `sh` or `zsh` script does not.
shebang_is_bash() {
  local IFS=' 	' w
  case "$1" in '#!'*) ;; *) return 1 ;; esac
  set -f
  set -- ${1#??}
  set +f
  [ "$#" -gt 0 ] || return 1
  w=${1##*/}
  if [ "$w" = env ]; then
    shift
    while [ "$#" -gt 0 ]; do
      case "$1" in -*) shift ;; *) break ;; esac
    done
    [ "$#" -gt 0 ] || return 1
    w=${1##*/}
  fi
  [ "$w" = bash ]
}

# script_stubs — one `<name>=<path>` line for each name of `runs/spec/stubs`
# whose `stub_real` path is a bash script (`shebang_is_bash`), sorted by name
# in the C locale. The notifiers and `gh` are left out: `build_stubs` gives
# them stubs that never exec a real binary, so what the host has under those
# names cannot reach a count. The first line is read with the `read` builtin.
# It runs outside every unit, so nothing it starts is counted.
script_stubs() {
  local n real line
  while IFS= read -r n; do
    case "$n" in ''|terminal-notifier|osascript|gh) continue ;; esac
    real=$(stub_real "$n") || continue
    line=
    IFS= read -r -n 256 line < "$real" 2>/dev/null || [ -n "$line" ] || continue
    shebang_is_bash "$line" || continue
    printf '%s=%s\n' "$n" "$real"
  done < "$SPECD/stubs" | LC_ALL=C sort -t= -k1,1
}

# THE SEVEN MEASURING CONDITIONS, one `cond <key> <value>` row each: `os` and
# `bash`, the host; `stubs`, `spec` and `fixture`, digests of the stub list,
# the unit specs and the fixtures; `u8-caller`, who U8's gate call runs as; and
# `script-stubs`, the stub names whose real binary is a bash script (`script_stubs`,
# comma-separated, `없음` when there is none), which the units' `BASH_ENV`
# traces into the count.
cond_rows() {
  local u s bashv caller l names=
  bashv=$("$REAL_BASH" -c 'printf %s "$BASH_VERSION"')
  s=$(for u in $UNITS; do cat "$SPECD/$u"; done | sha256)
  caller=dashboard
  if awk -F'\t' '$1 == "env" && $2 == "CC_PIPELINE_STAGE_ID" && $3 != "" && $3 != "@UNSET@" { f = 1 } END { exit !f }' "$SPECD/U8"; then
    caller=stage
  fi
  printf 'cond\tos\t%s\n' "$(uname -s)"
  printf 'cond\tbash\t%s\n' "$bashv"
  printf 'cond\tstubs\t%s\n' "$(sha256 < "$SPECD/stubs")"
  printf 'cond\tspec\t%s\n' "$s"
  printf 'cond\tfixture\t%s\n' "$(fixture_bytes | sha256)"
  printf 'cond\tu8-caller\t%s\n' "$caller"
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    names="${names:+$names,}${l%%=*}"
  done <<EOF
$(script_stubs)
EOF
  printf 'cond\tscript-stubs\t%s\n' "${names:-없음}"
}

# warn_script_stubs — before a measurement, one stderr line naming each stub
# whose real binary is a bash script, with its path: its count may differ from
# the baseline's for that reason alone, not for a regression.
warn_script_stubs() {
  local l list=
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    list="${list:+$list, }$l"
  done <<EOF
$(script_stubs)
EOF
  [ -z "$list" ] ||
    printf 'measure-spawn-count: 셸 스크립트로 잡힌 스텁 — %s — 셈이 기준선과 다를 수 있습니다\n' "$list" >&2
}

# ---------------------------------------------------------------------------
# Static count
# ---------------------------------------------------------------------------

# The tokenizer. One record per line on stdout:
#   C <line> <word> <quoted>   a word in command position
#   U <line> <word>            the previous C was a function name after all
#   D <line> <name>            a function definition
#   P <line> <word>            an assignment to PATH, in any position
#   E <line> <word> <quoted>   a simple command element of a pipeline of two or
#                              more elements, with its first word
#
# A pipeline is followed per frame: `PL` counts the elements a `|` or `|&` has
# closed, and the open element keeps its first word (`EH`, `EW`) or a mark that
# it is compound (`EC`). The pipeline ends at `;`, `;;`, `;&`, a newline, `&`,
# `&&`, `||` and the frame's close, except that a newline right after a `|`
# (`PJ`) continues it. `then`, `else`, `elif`, `do`, `!` and `time` pass through
# without being an element's first word, and so does an opening word that does
# not follow a `|`: in `while printf x | grep -q y; do` the element is `printf`.
# An opening word right after a `|` ends that pipeline, so in `x | { printf a |
# tr a b; }` the inner `printf` is an element too; and a function definition's
# `name()` starts a fresh element, so `f() { printf … | cut …; }` counts.
cat > "$WORK/extract.awk" <<'AWK'
function push(m) {
  sp++; M[sp] = m; AD[sp] = 0; BD[sp] = 0; KT[sp] = 0
  W[sp] = ""; IW[sp] = 0; Q[sp] = 0; QS[sp] = -1; CP[sp] = 1; RD[sp] = 0; FOR[sp] = 0
  PAT[sp] = 0; CD[sp] = 0; CW[sp] = 0; XB[sp] = 0; FN[sp] = 0; CO[sp] = 0
  WR[sp] = ""; WA[sp] = 0; TD[sp] = 0; ARR[sp] = 0; LW[sp] = ""; LL[sp] = 0
  PL[sp] = 0; PJ[sp] = 0; pelem(sp)
}
function pop() { if (M[sp] == "c") { fin(sp); pend(sp) } if (sp > 1) sp-- }
function pelem(k) { EH[k] = 0; EC[k] = 0; EW[k] = ""; EL[k] = 0; EQ[k] = 0 }
function pclose(k) { if (EH[k] && !EC[k]) print "E\t" EL[k] "\t" EW[k] "\t" EQ[k]; pelem(k) }
function ppipe(k) { pclose(k); PL[k]++; PJ[k] = 1 }
function pend(k) { if (PL[k] > 0) pclose(k); else pelem(k); PL[k] = 0; PJ[k] = 0 }
function pcomp(k) { if (!EH[k]) EC[k] = 1 }
function cidx(   k) { for (k = sp; k > 1; k--) if (M[k] == "c") return k; return 1 }
function addc(t,   k) { k = cidx(); W[k] = W[k] t; IW[k] = 1 }
function qmark(k) { if (QS[k] < 0) QS[k] = length(W[k]); Q[k] = 1; IW[k] = 1 }
function emit(k, w, q) {
  print "C\t" NR "\t" w "\t" q; LW[k] = w; LL[k] = NR
  if (!EH[k] && !EC[k]) { EH[k] = 1; EW[k] = w; EL[k] = NR; EQ[k] = q }
}
function cmdword(k, w, q, pre) {
  if (pre ~ /^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?=/) return
  if (!q) {
    if (w == "exec") return
    if (w == "command") { CO[k] = 1; return }
    if (CO[k] && w ~ /^-/) { if (w ~ /[vV]/) { CO[k] = 0; CP[k] = 0 } return }
    # A compound command right after a `|` is that pipeline's last element and
    # holds no simple command of its own; the commands inside it start afresh,
    # so a pipeline inside it is counted as any other.
    if (PL[k] > 0 && !EH[k] && w ~ /^(while|until|if|\{|case|for|select|\[\[)$/) { pelem(k); PL[k] = 0; PJ[k] = 0 }
    if (w ~ /^(if|then|else|elif|do|while|until|!|\{|time)$/) return
    if (w ~ /^(fi|done|\}|esac)$/) { EC[k] = 1; CP[k] = 0; CO[k] = 0; return }
    if (w == "case") { CW[k] = 1; CP[k] = 0; return }
    if (w == "for" || w == "select") { FOR[k] = 1; CP[k] = 0; return }
    if (w == "function") { FN[k] = 1; CP[k] = 0; return }
    if (w == "[[") { XB[k] = 1; CP[k] = 0; return }
  }
  # A name after `command` bypasses functions, which the flag 2 says.
  if (CO[k]) q = 2
  CO[k] = 0
  emit(k, w, q); CP[k] = 0
  if (q != 1 && w ~ /^(env|nohup|nice|timeout|xargs|sudo)$/) { WR[k] = w; WA[k] = 0; TD[k] = 0; CP[k] = 1 }
}
function fin(k,   w, q, pre) {
  if (!IW[k]) return
  w = W[k]; q = Q[k]; pre = (QS[k] >= 0) ? substr(w, 1, QS[k]) : w
  W[k] = ""; IW[k] = 0; Q[k] = 0; QS[k] = -1
  if (pre ~ /^PATH\+?=/) print "P\t" NR "\t" w
  if (ARR[k]) return
  if (RD[k]) { if (RD[k] == 2) { HN++; HD[HN] = w; HDD[HN] = HDASH } RD[k] = 0; return }
  if (FN[k]) { FN[k] = 0; print "D\t" NR "\t" w; return }
  if (FOR[k]) { if (!q && w == "do") { FOR[k] = 0; CP[k] = 1 } return }
  if (CW[k] == 1) { CW[k] = 2; return }
  if (CW[k] == 2) { if (!q && w == "in") { CW[k] = 0; PAT[k] = 1; CD[k]++ } return }
  if (PAT[k]) { if (!q && w == "esac") { CD[k]--; PAT[k] = 0; CP[k] = 0; EC[k] = 1 } return }
  if (XB[k]) { if (!q && w == "]]") XB[k] = 0; return }
  if (!CP[k]) return
  if (WR[k] != "") {
    if (WA[k] > 0) { WA[k]--; return }
    if (w ~ /^-/) {
      if (WR[k] == "xargs" && w ~ /^-[InLPdsE]$/) WA[k] = 1
      if (WR[k] == "nice" && w == "-n") WA[k] = 1
      if (WR[k] == "timeout" && w ~ /^-[sk]$/) WA[k] = 1
      if (WR[k] == "env" && w ~ /^-[uCS]$/) WA[k] = 1
      if (WR[k] == "sudo" && w ~ /^-[ugCDhpRrTU]$/) WA[k] = 1
      return
    }
    if (WR[k] == "env" && pre ~ /^[A-Za-z_][A-Za-z0-9_]*=/) return
    if (WR[k] == "timeout" && !TD[k]) { TD[k] = 1; return }
    WR[k] = ""; TD[k] = 0
  }
  cmdword(k, w, q, pre)
}
function sep(k) { fin(k); CP[k] = 1; WR[k] = ""; CO[k] = 0 }
BEGIN { sp = 0; push("c"); HN = 0; HI = 0; INHD = 0 }
{
  if (INHD) {
    t = $0
    if (HDD[HI]) sub(/^\t+/, "", t)
    if (t == HD[HI]) { HI++; if (HI > HN) { INHD = 0; HN = 0; HI = 0 } }
    next
  }
  s = $0 "\n"; n = length(s); j = 1; CONT = 0
  while (j <= n) {
    ch = substr(s, j, 1); nx = substr(s, j + 1, 1); m = M[sp]
    if (m == "s") { if (ch == "'") sp--; else addc(ch); j++; continue }
    if (m == "e") {
      if (ch == "\\") { addc(nx); j += 2; continue }
      if (ch == "'") sp--; else addc(ch)
      j++; continue
    }
    if (m == "d") {
      if (ch == "\\") { if (nx != "\n") addc(nx); j += 2; continue }
      if (ch == "\"") { sp--; j++; continue }
      if (ch == "$" && nx == "(" && substr(s, j + 2, 1) == "(") { addc("$"); push("a"); j += 3; continue }
      if (ch == "$" && nx == "(") { addc("$("); push("c"); j += 2; continue }
      if (ch == "$" && nx == "{") { addc("${"); push("b"); j += 2; continue }
      if (ch == "`") { addc("$("); push("c"); KT[sp] = 1; j++; continue }
      addc(ch); j++; continue
    }
    if (m == "b") {
      if (ch == "\\") { addc(ch nx); j += 2; continue }
      if (ch == "}") { if (BD[sp] > 0) { BD[sp]--; addc(ch) } else { addc("}"); sp-- } j++; continue }
      if (ch == "{") { BD[sp]++; addc(ch); j++; continue }
      if (ch == "\"") { push("d"); j++; continue }
      if (ch == "'" && M[sp - 1] != "d") { push("s"); j++; continue }
      if (ch == "$" && nx == "(" && substr(s, j + 2, 1) == "(") { addc("$"); push("a"); j += 3; continue }
      if (ch == "$" && nx == "(") { addc("$("); push("c"); j += 2; continue }
      if (ch == "$" && nx == "{") { addc("${"); push("b"); j += 2; continue }
      if (ch == "`") { addc("$("); push("c"); KT[sp] = 1; j++; continue }
      addc(ch); j++; continue
    }
    if (m == "a") {
      if (ch == "(") { AD[sp]++; j++; continue }
      if (ch == ")") {
        if (AD[sp] > 0) { AD[sp]--; j++; continue }
        sp--; j += (nx == ")") ? 2 : 1; continue
      }
      if (ch == "$" && nx == "(" && substr(s, j + 2, 1) != "(") { push("c"); j += 2; continue }
      if (ch == "`") { push("c"); KT[sp] = 1; j++; continue }
      j++; continue
    }
    i = sp
    if (ch == "\\") {
      if (nx == "\n") { CONT = 1; j += 2; continue }
      qmark(i); addc(nx); j += 2; continue
    }
    if (XB[i] && W[i] != "]]" && ch ~ /[()|&<>]/) { addc(ch); j++; continue }
    if (ch == " " || ch == "\t") { fin(i); j++; continue }
    if (ch == "\n") { if (PJ[i]) { fin(i); j++; continue } sep(i); pend(i); j++; continue }
    if (ch == "#" && !IW[i]) { j = n; continue }
    PJ[i] = 0
    if (ch == "'") { qmark(i); push("s"); j++; continue }
    if (ch == "$" && nx == "'") { qmark(i); push("e"); j += 2; continue }
    if (ch == "\"") { qmark(i); push("d"); j++; continue }
    if (ch == "$" && nx == "(" && substr(s, j + 2, 1) == "(") { addc("$"); push("a"); j += 3; continue }
    if (ch == "$" && nx == "(") { addc("$("); push("c"); j += 2; continue }
    if (ch == "$" && nx == "{") { addc("${"); push("b"); j += 2; continue }
    if (ch == "`") {
      if (KT[i]) { pop(); j++; continue }
      addc("$("); push("c"); KT[sp] = 1; j++; continue
    }
    if (ch == "(") {
      rest = substr(s, j + 1)
      if (IW[i] && W[i] ~ /=$/) { push("c"); ARR[sp] = 1; j++; continue }
      if (rest ~ /^[ \t]*\)/ && (IW[i] || LL[i] == NR)) {
        if (IW[i]) { nm = W[i]; W[i] = ""; IW[i] = 0; Q[i] = 0 }
        else { nm = LW[i]; print "U\t" NR "\t" nm }
        print "D\t" NR "\t" nm
        FN[i] = 0; CP[i] = 1; pelem(i)
        j = j + index(rest, ")") + 1; continue
      }
      if (PAT[i]) { j++; continue }
      if (!IW[i] && CP[i] && nx == "(") { pcomp(i); push("a"); j += 2; continue }
      if (!IW[i] && CP[i]) { pcomp(i); push("c"); j++; continue }
      addc(ch); j++; continue
    }
    if (ch == ")") {
      if (PAT[i]) { fin(i); PAT[i] = 0; CP[i] = 1; pelem(i); j++; continue }
      pop(); j++; continue
    }
    if (ch == ";") {
      fin(i); pend(i)
      if (nx == ";") { j += 2; if (substr(s, j, 1) == "&") j++; if (CD[i] > 0) PAT[i] = 1; CP[i] = 0; continue }
      if (nx == "&") { j += 2; if (CD[i] > 0) PAT[i] = 1; CP[i] = 0; continue }
      if (!FOR[i]) CP[i] = 1
      WR[i] = ""; CO[i] = 0; j++; continue
    }
    if (ch == "&") {
      if (nx == ">") { fin(i); RD[i] = 1; j += 2; if (substr(s, j, 1) == ">") j++; continue }
      sep(i); pend(i); j += (nx == "&") ? 2 : 1; continue
    }
    if (ch == "|") {
      if (PAT[i]) { fin(i); j++; continue }
      if (nx == "|") { sep(i); pend(i); j += 2; continue }
      sep(i); ppipe(i); j += (nx == "&") ? 2 : 1; continue
    }
    if (ch == "<" || ch == ">") {
      if (IW[i] && !Q[i] && W[i] ~ /^[0-9]+$/) { W[i] = ""; IW[i] = 0 } else fin(i)
      if (nx == "(") { push("c"); j += 2; continue }
      if (ch == "<" && nx == "<" && substr(s, j + 2, 1) == "<") { RD[i] = 1; j += 3; continue }
      if (ch == "<" && nx == "<") {
        j += 2; HDASH = 0
        if (substr(s, j, 1) == "-") { HDASH = 1; j++ }
        RD[i] = 2; continue
      }
      j++; c2 = substr(s, j, 1)
      if (c2 == ">" || c2 == "&" || c2 == "|") j++
      RD[i] = 1; continue
    }
    addc(ch); j++
  }
  if (HN > 0 && !CONT && HI == 0) { INHD = 1; HI = 1 }
}
AWK

# extract <file> — the tokenizer's records, prefixed with the file. A relative
# path is read from the repository root, an absolute one as it is.
extract() {
  local p=$REPO/$1
  case "$1" in /*) p=$1 ;; esac
  awk -v f="$1" -F'\t' 'BEGIN { OFS = "\t" } { print f, $0 }' \
    <(awk -f "$WORK/extract.awk" "$p")
}

# The function names every orchestrator and hook file defines: a word that is
# one of them is a function call wherever it is defined, since the targets
# source each other's libraries. The suites (`test-*.sh`) are left out: they
# define stand-ins named like real commands, and no target sources them.
DEFS=""
static_defs() {
  local f
  [ -n "$DEFS" ] && return 0
  DEFS=" $( ( cd "$REPO" && find plugins/cc-cmds/orchestrator plugins/cc-cmds/hooks -type f -name '*.sh' ! -name 'test-*' ) | LC_ALL=C sort |
    while IFS= read -r f; do LC_ALL=C awk -f "$WORK/extract.awk" "$REPO/$f"; done |
    awk -F'\t' '$1 == "D" { print $3 }' | LC_ALL=C sort -u | tr '\n' ' ') "
}

# commands <file> — the file's C records with the undone ones removed, as
# `<line> <word>` lines.
commands() {
  extract "$1" | awk -F'\t' '
    $2 == "C" { n++; L[n] = $3; Wd[n] = $4 }
    $2 == "U" { for (k = n; k > 0; k--) if (L[k] == $3 && Wd[k] == $4) { Wd[k] = ""; break } }
    $2 == "C" { F[n] = $5 }
    END { for (k = 1; k <= n; k++) if (Wd[k] != "") print L[k] "\t" Wd[k] "\t" F[k] }'
}

# path_names <file> — the distinct names the file runs through PATH.
path_names() {
  static_defs
  commands "$1" | awk -F'\t' -v b="$BUILTINS" -v d="$DEFS" '
    $2 ~ /^[A-Za-z_][A-Za-z0-9_.+-]*$/ && index(b, " " $2 " ") == 0 && ($3 == 2 || index(d, " " $2 " ") == 0) { print $2 }' |
    LC_ALL=C sort -u
}

abspath_count() {
  commands "$1" | awk -F'\t' '$2 ~ /^\// || $2 ~ /^\$\{[A-Za-z_][A-Za-z0-9_]*:?[-=]\// { n++ } END { print n + 0 }'
}

# pipeline_count <file> — the pipeline elements whose first word is a builtin,
# the processes the run count misses.
pipeline_count() {
  extract "$1" | awk -F'\t' -v b="$BUILTINS" '$2 == "E" && index(b, " " $4 " ") > 0 { n++ } END { print n + 0 }'
}

static_report() {
  local t out lines
  for t in $TARGETS; do
    printf 'abspath.%s=%s\n' "$t" "$(abspath_count "$t")"
    printf 'pipeline.%s=%s\n' "$t" "$(pipeline_count "$t")"
    out=$(path_names "$t" | LC_ALL=C comm -23 - <(LC_ALL=C sort -u "$SPECD/stubs") | tr '\n' ',' | sed 's/,$//')
    if [ -n "$out" ]; then
      printf 'outside.%s=%s\n' "$t" "$(printf '%s' "$out" | tr ',' '\n' | awk 'END { print NR }')"
      printf 'outside-names.%s=%s\n' "$t" "$out"
    else
      printf 'outside.%s=0\n' "$t"
    fi
    lines=$(extract "$t" | awk -F'\t' '$2 == "P" { printf "%s%s", s, $3; s = "," }')
    printf 'pathrewrite.%s=%s\n' "$t" "${lines:-none}"
  done
}

all_names() {
  local t
  for t in $TARGETS; do path_names "$t"; done | LC_ALL=C sort -u
}

# ---------------------------------------------------------------------------
# Counting apparatus
# ---------------------------------------------------------------------------

ENVF="$WORK/env.sh"
# The trap's variables carry the `__mscx_` prefix, which no target uses: the
# trap runs inside the target's functions, so a name a target also declares
# local is overwritten between two of its commands. `liveness.sh` keeps its
# `ps` words in a local array `__cc_w`, and a trap writing that name made every
# live stage read as dead.
cat > "$ENVF" <<'ENVEOF'
set -T
__mscx_last=0
__mscx_in=
__mscx_pid=$$
__mscx_q="'"
trap '[ -n "$__mscx_in" ] || { __mscx_in=1; [ -z "$CC_SPAWN_STUBS" ] || case $PATH in "$CC_SPAWN_STUBS":*) ;; *) PATH="$CC_SPAWN_STUBS:$PATH" ;; esac; if [ "$BASH_SUBSHELL" != "$__mscx_last" ]; then __mscx_last=$BASH_SUBSHELL; __mscx_s=$(/bin/sh -c "/bin/ps -o ppid= -p \$PPID") || :; __mscx_pid=${__mscx_s// /}; echo "$__mscx_pid fork ${FUNCNAME[*]:-main}" >> "$CC_SPAWN_LOG"; export CC_SPAWN_SELF=$__mscx_pid; fi; __mscx_c=$BASH_COMMAND; __mscx_w=; while [ -n "$__mscx_c" ]; do __mscx_w=${__mscx_c%%[[:space:]]*}; case $__mscx_w in [A-Za-z_]*=*\$\(*|[A-Za-z_]*=*\`*) __mscx_c=; __mscx_w= ;; [A-Za-z_]*=\"*\"|[A-Za-z_]*="$__mscx_q"*"$__mscx_q") __mscx_c=${__mscx_c#"$__mscx_w"}; __mscx_c=${__mscx_c#"${__mscx_c%%[![:space:]]*}"}; __mscx_w= ;; [A-Za-z_]*=*\"*|[A-Za-z_]*=*"$__mscx_q"*) __mscx_c=; __mscx_w= ;; [A-Za-z_]*=*|exec|command) __mscx_c=${__mscx_c#"$__mscx_w"}; __mscx_c=${__mscx_c#"${__mscx_c%%[![:space:]]*}"}; __mscx_w= ;; *) break ;; esac; done; case "$__mscx_w" in "") ;; *) case " $CC_SPAWN_NAMES " in *" $__mscx_w "*) type -t "$__mscx_w" > "$CC_SPAWN_T.$__mscx_pid" 2>/dev/null || :; __mscx_t=; read -r __mscx_t < "$CC_SPAWN_T.$__mscx_pid" || :; [ "$__mscx_t" != file ] || echo "$__mscx_pid call $__mscx_w ${FUNCNAME[*]:-main}" >> "$CC_SPAWN_LOG" ;; esac ;; esac; __mscx_in=; }; :' DEBUG
ENVEOF

# build_stubs <dir> <log> <names-file> [<gh responses dir>] — one stub per
# name that `stub_real` resolves: on the original PATH less its `.shim` and
# `shims` directories, else less its `.shim` directories only (above). The
# notifiers always get a stub that
# does nothing, and `gh` a stub that answers from the fixture's responses; a
# name the host does not have gets no stub, so `command -v` still says so.
# Every stub begins with the same two lines: the ` self` mark when its pid is
# the inherited `CC_SPAWN_SELF`, and its log line. Nothing in a stub forks.
#
# `sleep` is the cycle counter when `CC_SPAWN_SLEEP_CYCLE` is set: a call whose
# arguments are exactly that value bumps the count in `CC_SPAWN_SLEEP_COUNTER`
# and logs ` arg=<v> cycle=<k>`; it returns 0 at once until the count reaches
# `CC_SPAWN_SLEEP_STOP`, and then touches `<counter>.stop` and sleeps for a day
# instead of returning, until the tool kills the unit. Any other call sleeps.
build_stubs() {
  local dir=$1 log=$2 names=$3 resp=${4:-} n real head
  mkdir -p "$dir"
  head='#!/bin/sh\ns=; [ "$$" != "${CC_SPAWN_SELF:-}" ] || s=" self"\n'
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    case "$n" in
      terminal-notifier|osascript)
        printf "$head"'echo "$$ exec %s ppid=$PPID$s" >> "%s"\nexit 0\n' "$n" "$log" > "$dir/$n" ;;
      sleep)
        real=$(stub_real sleep) || continue
        {
          printf "$head"
          printf 'if [ -n "${CC_SPAWN_SLEEP_CYCLE:-}" ] && [ "$*" = "$CC_SPAWN_SLEEP_CYCLE" ]; then\n'
          printf '  k=0; read -r k < "$CC_SPAWN_SLEEP_COUNTER" || :; k=$((k + 1))\n'
          printf '  printf "%%s\\n" "$k" > "$CC_SPAWN_SLEEP_COUNTER"\n'
          printf '  echo "$$ exec sleep ppid=$PPID$s arg=$* cycle=$k" >> "%s"\n' "$log"
          printf '  [ "$k" -ge "$CC_SPAWN_SLEEP_STOP" ] || exit 0\n'
          printf '  : > "$CC_SPAWN_SLEEP_COUNTER.stop"\n'
          printf '  CC_SPAWN_SELF=$$; export CC_SPAWN_SELF\n  exec "%s" 86400\nfi\n' "$real"
          printf 'echo "$$ exec sleep ppid=$PPID$s" >> "%s"\n' "$log"
          printf 'CC_SPAWN_SELF=$$; export CC_SPAWN_SELF\nexec "%s" "$@"\n' "$real"
        } > "$dir/$n" ;;
      gh)
        {
          printf "$head"'echo "$$ exec gh ppid=$PPID$s" >> "%s"\n' "$log"
          printf 'key="$*"\n'
          printf 'if [ -f "%s/gh.tsv" ]; then\n' "$resp"
          printf '  while IFS="\t" read -r k rc out; do\n'
          printf '    if [ "$k" = "$key" ]; then\n'
          printf '      if [ -n "$out" ] && [ "$out" != - ]; then %s "%s/$out"; fi\n' "$(stub_real cat)" "$resp"
          printf '      exit "$rc"\n    fi\n  done < "%s/gh.tsv"\nfi\n' "$resp"
          printf 'echo "$key" >> "%s.gh-miss"\n' "$log"
          printf 'echo "gh stub: no fixture response for: $key" >&2\nexit 1\n'
        } > "$dir/gh" ;;
      *)
        real=$(stub_real "$n") || continue
        printf "$head"'echo "$$ exec %s ppid=$PPID$s" >> "%s"\nCC_SPAWN_SELF=$$; export CC_SPAWN_SELF\nexec "%s" "$@"\n' \
          "$n" "$log" "$real" > "$dir/$n" ;;
    esac
    chmod +x "$dir/$n"
  done < "$names"
}

# tally <log> <lines> — `<count> <fork lines> <stub lines> <self lines>
# <unattributed> <bypass> <distinct>` over the first <lines> lines of the log.
# <count> is the fork lines plus the stub lines without the ` self` mark.
# <bypass> is the call lines no stub line paired with: a command the trap saw
# run by name that did not go through its stub, i.e. a process the count missed.
# A target that puts other directories in front of the stubs is what produces
# it. <distinct> is the number of distinct pids, for diagnosis only.
tally() {
  head -n "$2" "$1" | awk '
    $2 == "call" { q[$1 SUBSEP $3]++; next }
    $2 == "fork" { pid[$1] = 1; nf++; next }
    $2 == "exec" {
      pid[$1] = 1; ne++; pp = $4; sub(/^ppid=/, "", pp)
      for (i = 5; i <= NF; i++) if ($i == "self") { ns++; break }
      if (q[$1 SUBSEP $3] > 0) q[$1 SUBSEP $3]--
      else if (q[pp SUBSEP $3] > 0) q[pp SUBSEP $3]--
      else un++
    }
    END {
      for (p in pid) d++; for (k in q) by += q[k]
      printf "%d %d %d %d %d %d %d\n", nf + ne - ns, nf, ne, ns, un, by, d
    }'
}

lines_of() { awk 'END { print NR }' "$1" 2>/dev/null || echo 0; }

# calibrate_run <dir> <script> — one traced run of a calibration script with
# the stubs of <dir>, into a log emptied first: the stubs write `<dir>/log`.
calibrate_run() {
  local d=$1 log="$1/log"
  : > "$log"
  ( unset CC_SPAWN_SELF CC_SPAWN_SLEEP_CYCLE
    export BASH_ENV="$ENVF" CC_SPAWN_LOG="$log" CC_SPAWN_T="$d/t" CC_SPAWN_NAMES="grep sed tr" \
      CC_SPAWN_STUBS="$d/stubs"
    PATH="$d/stubs:$ORIG_PATH"; exec "$REAL_BASH" "$2" )
}

calibrate() {
  local d="$WORK/calibrate" log
  mkdir -p "$d"
  log="$d/log"; : > "$log"
  printf 'grep\nsed\ntr\n' > "$d/names"
  build_stubs "$d/stubs" "$log" "$d/names"
  cat > "$d/target.sh" <<'EOF'
a=$(printf x)
b=$(sed -n 1p /dev/null)
( : )
grep -c x /dev/null >/dev/null
f() { c=$(tr a b </dev/null); }
f
n=0; while [ $n -lt 3 ]; do n=$((n+1)); done
/usr/bin/true
EOF
  calibrate_run "$d" "$d/target.sh" || die2 "교정 대상이 실패했습니다"
  set -- $(tally "$log" "$(lines_of "$log")")
  printf 'calibrate=%s\ncalibrate.fork=%s\ncalibrate.exec=%s\ncalibrate.self=%s\ncalibrate.unattributed=%s\ncalibrate.distinct=%s\n' \
    "$1" "$2" "$3" "$4" "$5" "$7"
  # The pipeline omission, apart from the target above: a builtin element forks
  # a process the count misses, so two processes count 1; a function element's
  # child runs the trap as a subshell, so its two processes count 2.
  printf '%s\n' "printf 'x\\n' | tr x y >/dev/null" > "$d/pipeline-builtin.sh"
  printf '%s\n' "f() { printf 'y\\n'; }" "f | tr y z >/dev/null" > "$d/pipeline-function.sh"
  calibrate_run "$d" "$d/pipeline-builtin.sh" || die2 "빌트인 파이프라인 교정 줄이 실패했습니다"
  set -- $(tally "$log" "$(lines_of "$log")")
  printf 'calibrate.pipeline-builtin=%s\n' "$1"
  calibrate_run "$d" "$d/pipeline-function.sh" || die2 "함수 파이프라인 교정 줄이 실패했습니다"
  set -- $(tally "$log" "$(lines_of "$log")")
  printf 'calibrate.pipeline-function=%s\n' "$1"
}

# ---------------------------------------------------------------------------
# Units
# ---------------------------------------------------------------------------

# subst <value> — the placeholders of the spec format, filled.
subst() {
  local v=$1
  v=${v//@ROOT@/$ROOT}; v=${v//@REPO@/$REPO}; v=${v//@ORCH@/$ORCH}; v=${v//@HOOKS@/$HOOKS}
  v=${v//@EMPTY@/$EMPTY}; v=${v//@NOW@/$NOW}; v=${v//@H@/$H}
  printf '%s' "$v"
}

# fill_tree <dir> — the placeholders filled in every copied file.
fill_tree() {
  local f
  find "$1" -type f | while IFS= read -r f; do
    grep -q '@[A-Z]*@' "$f" 2>/dev/null || continue
    LC_ALL=C sed -e "s|@ROOT@|$ROOT|g" -e "s|@REPO@|$REPO|g" -e "s|@NOW@|$NOW|g" \
      -e "s|@ORCH@|$ORCH|g" "$f" > "$f.fill" && mv "$f.fill" "$f"
  done
}

# chain <ledger> <run-id> — every `prev=@PREV@` replaced by the digest of the
# row before it, anchored on the block heading as `gate_chain_verify` is.
chain() {
  local f=$1 rid=$2 prev line out
  prev=$(printf '%s' "## 실행 ${rid}" | sha256)
  out="$f.chain"; : > "$out"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "- \`"*"prev=@PREV@")
        line=${line%@PREV@}$prev
        printf '%s\n' "$line" >> "$out"
        prev=$(printf '%s' "$line" | sha256) ;;
      *) printf '%s\n' "$line" >> "$out" ;;
    esac
  done < "$f"
  mv "$out" "$f"
}

# The ledger writer of `fixture append` and `twin`, one perl process per ledger:
# a shell loop would run `shasum` once per row, and a twin ledger holds
# thousands of rows. The chain is the one `chain` above and `gate_chain_verify`
# walk: the run heading's digest, then each row's, a row being a line that
# starts with "- `" and its digest that of its bytes without the newline.
#   ledger.pl append <ledger> <run-id> <rows-file>
#   ledger.pl grow <ledger> <run-id> <bytes> [stage-result <kind> <log-dir> <ms>]
cat > "$WORK/ledger.pl" <<'PERL'
use strict; use warnings; use Digest::SHA qw(sha256_hex);
my ($mode, $f, $rid, @a) = @ARGV;
my $prev = sha256_hex("## 실행 $rid");
my ($size, $endnl) = (0, 1);
if (open my $in, '<', $f) {
  binmode $in; local $/; my $all = <$in>; close $in;
  $all = '' unless defined $all;
  $size = length $all;
  $endnl = ($all eq '' || substr($all, -1) eq "\n");
  for my $l (split /\n/, $all) { $prev = sha256_hex($l) if index($l, "- `") == 0; }
}
open my $out, '>>', $f or die "$f: $!\n";
binmode $out;
if (!$endnl) { print $out "\n"; $size++; }
sub emit { my ($row) = @_; $row .= $prev; print $out "$row\n"; $size += length($row) + 1; $prev = sha256_hex($row); }
if ($mode eq 'append') {
  open my $r, '<', $a[0] or die "$a[0]: $!\n";
  binmode $r;
  while (my $l = <$r>) {
    chomp $l;
    next if $l eq '';
    if ($l =~ s/prev=\@PREV\@$/prev=/) { emit($l); } else { print $out "$l\n"; $size += length($l) + 1; }
  }
  close $r;
} elsif ($mode eq 'grow') {
  my ($bytes, $rk, $kind, $logdir, $ms) = @a;
  my $pad = 'x' x 200;
  my $n = 0;
  while ($size < $bytes) {
    $n++;
    if (defined $rk && $rk eq 'stage-result') {
      my $id = sprintf('T%05d', $n);
      my $sid = sprintf('00000000-0000-4000-8000-%012d', $n);
      emit("- `stage-result` | 세그먼트=$id | 종류=$kind | 파견 id=$id | 실행 버전=1 | 세션 id=$sid | 종단 부류=정상 완료 | 근거=$pad | prev=");
      open my $lg, '>', "$logdir/$id#1.json" or die "$logdir/$id#1.json: $!\n";
      print $lg "{\"type\":\"result\",\"session_id\":\"$sid\",\"duration_ms\":$ms}\n";
      close $lg;
    } else {
      emit("- `자율 승인` | kind=measure-twin | 결정=기록 | 대상=- | 세그먼트=- | 근거=$pad | prev=");
    }
  }
} else { die "ledger.pl: unknown mode $mode\n"; }
close $out or die "$f: $!\n";
PERL

# twin_grow <args> — the `twin inflate` row applied in the copy root.
twin_grow() {
  local glob=$1 bytes=$2 rid=${3:-} rk=${4:-} kind=${5:-} logd=${6:-} ms=${7:-} f n=0
  [ -n "$rid" ] || die2 "${U}: twin 행에 실행 id 가 없습니다"
  case "$bytes" in ''|*[!0-9]*) die2 "${U}: twin 행의 바이트가 정수가 아닙니다 — $bytes" ;; esac
  if [ -n "$rk" ]; then
    [ "$rk" = stage-result ] && [ -n "$kind" ] && [ -n "$logd" ] && [ -n "$ms" ] \
      || die2 "${U}: twin 행의 행 종류 꼴이 아닙니다 — $*"
    mkdir -p "$ROOT/$logd"
  fi
  for f in $ROOT/$glob; do
    [ -f "$f" ] || continue
    n=$((n + 1))
    if [ -n "$rk" ]; then
      perl "$WORK/ledger.pl" grow "$f" "$rid" "$bytes" "$rk" "$kind" "$ROOT/$logd" "$ms" || die2 "${U}: 원장 키우기 실패 — $f"
    else
      perl "$WORK/ledger.pl" grow "$f" "$rid" "$bytes" || die2 "${U}: 원장 키우기 실패 — $f"
    fi
  done
  [ "$n" -gt 0 ] || die2 "${U}: twin 글롭이 가리키는 원장이 없습니다 — $glob"
}

# manifest_fill <manifest> — the target-map, plan and binding digests a
# kickoff writes, computed from the filled manifest.
manifest_fill() {
  local m=$1 td pd bd line
  td=$(grep '^- `target` ' "$m" | sed 's/[[:space:]]\{1,\}/ /g' | LC_ALL=C sort | sha256)
  pd=$(awk '/^```json$/ { f = 1; next } f && /^```$/ { exit } f' "$m" | sha256)
  LC_ALL=C sed -e "s|@TD@|$td|" -e "s|@PD@|$pd|" "$m" > "$m.fill" && mv "$m.fill" "$m"
  bd=$(cd "$(dirname "$m")" && CC_ORCH_SOURCE_ONLY=1 MANIFEST="$m" "$REAL_BASH" -c \
    '. "$1/run.sh"; MANIFEST="$2"; binding_set_bytes' _ "$ORCH" "$m" | sha256)
  [ -n "$bd" ] || die2 "구속 다이제스트 계산 실패: $m"
  : > "$m.fill"
  while IFS= read -r line || [ -n "$line" ]; do
    printf '%s\n' "$line" >> "$m.fill"
    [ "$line" = "## 인가" ] && printf '**구속 다이제스트**: %s\n' "$bd" >> "$m.fill"
  done < "$m"
  mv "$m.fill" "$m"
}

# kill_tree <pid…> — each launched target and its whole process group, by KILL.
# The count is already cut at a log line when this runs, so how a target tears
# down does not matter; and `checks.sh` answers TERM by releasing its pid file
# and carrying on, so a TERM would leave the wait below hanging.
kill_tree() {
  local p
  for p in "$@"; do kill -KILL -- "-$p" 2>/dev/null || kill -KILL "$p" 2>/dev/null; done
  for p in "$@"; do wait "$p" 2>/dev/null; done
}

# live_start <prefix> — a stand-in stage process, its pid in `<prefix>.pid`
# and its start time in `<prefix>.start` under the copy root, the way the
# liveness reader compares them. The pid is left in LIVE_PID.
live_start() {
  sleep 600 &
  LIVE_PID=$!
  disown "$LIVE_PID" 2>/dev/null
  printf '%s' "$LIVE_PID" > "$ROOT/$1.pid"
  LC_ALL=C ps -o lstart= -p "$LIVE_PID" | sed 's/[[:space:]]\{1,\}/ /g;s/^ //;s/ $//' > "$ROOT/$1.start"
}

# runs_twin_add <run-dir> <n> [<index>] — the `runs-twin live` row applied in
# the copy root (see the spec grammar above). Each added run `<run-dir>-x<j>`
# is a copy of <run-dir> as it stands at the row's place, so a reader that
# judges a run finds in it what it finds in the unit's own: the ledger, the
# heartbeat, the `done` file. A `ledger-path` naming a file under <run-dir>
# names the copy's file instead, so the added runs do not share one ledger.
# Every `<name>.pid` with its `.start` becomes a fresh stand-in process, and a
# copy with no `S1.pid` gets one. A copy with no `watch.heartbeat` gets an empty
# one, written now: a reader that walks the run root's heartbeats (watch's
# host-load line) counts each added run as one whose watcher beats. With an
# index, each added run's id (the directory's name) is appended to that file,
# created when absent: the status line and the pane pick their runs from the
# session index only, so a run not listed there is one they never
# look at. A <run-dir> that does not exist (a unit that has no run of its own)
# gives copies holding only the stand-in and the heartbeat.
runs_twin_add() {
  local src=$1 k=$2 idx=${3:-} j d pf seg lp line out
  for ((j = 1; j <= k; j++)); do
    d="$src-x$j"
    mkdir -p "$ROOT/$d" || die2 "mkdir 실패: $d"
    if [ -d "$ROOT/$src" ]; then
      cp -R "$ROOT/$src/." "$ROOT/$d/" || die2 "${U}: runs-twin 런 복사 실패 — $d"
    fi
    lp="$ROOT/$d/ledger-path"
    if [ -f "$lp" ]; then
      out=""
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in "$ROOT/$src/"*) line="$ROOT/$d/${line#"$ROOT/$src/"}" ;; esac
        out="$out$line
"
      done < "$lp"
      printf '%s' "$out" > "$lp"
    fi
    for pf in "$ROOT/$d"/*.pid; do
      [ -f "$pf" ] && [ -f "${pf%.pid}.start" ] || continue
      seg=${pf##*/}; seg=${seg%.pid}
      live_start "$d/$seg"
      lives="$lives $LIVE_PID"
    done
    if [ ! -f "$ROOT/$d/S1.pid" ]; then
      live_start "$d/S1"
      lives="$lives $LIVE_PID"
    fi
    [ -f "$ROOT/$d/watch.heartbeat" ] || : > "$ROOT/$d/watch.heartbeat"
    if [ -n "$idx" ]; then
      mkdir -p "$(dirname "$ROOT/$idx")" || die2 "mkdir 실패: $(dirname "$idx")"
      printf '%s\n' "${d##*/}" >> "$ROOT/$idx"
    fi
  done
}

# clause_fixture <id> <round> <worktree> — the `fixture clause` verb: what the
# gate's dispatch half leaves for `clause-run` (see the spec grammar above).
# The worktree's ledger is its only `docs/pipeline-run/<run-id>.md`, and the
# alias is the target row of the last filled manifest whose `메인 워크트리` is
# the worktree.
clause_fixture() {
  local id=$1 k=$2 main="$ROOT/$3" led="" f rid rd b tree sha al rows
  for f in "$main"/docs/pipeline-run/*.md; do
    case "$f" in *.plan.md) continue ;; esac
    [ -f "$f" ] || continue
    [ -z "$led" ] || die2 "${U}: clause 픽스처의 원장이 하나가 아닙니다 — $3"
    led=$f
  done
  [ -n "$led" ] || die2 "${U}: clause 픽스처의 원장이 없습니다 — $3/docs/pipeline-run"
  [ -n "$FIX_MANIFEST" ] || die2 "${U}: clause 픽스처 앞에 fixture manifest 행이 없습니다"
  al=$(awk -v m="메인 워크트리=$main" 'index($0, "- `target` ") == 1 && index($0, "| " m " |") {
         n = split($0, f, " \\| "); for (i = 1; i <= n; i++) if (f[i] ~ /^별칭=/) { sub(/^별칭=/, "", f[i]); print f[i]; exit } }' "$FIX_MANIFEST")
  [ -n "$al" ] || die2 "${U}: clause 픽스처의 워크트리를 메인 워크트리로 지닌 대상이 매니페스트에 없습니다 — $3"
  rid=${led##*/}; rid=${rid%.md}
  rd="${XDG_STATE_HOME:-}/cc-cmds/run/$rid"
  [ -n "${XDG_STATE_HOME:-}" ] || die2 "${U}: clause 픽스처에는 env XDG_STATE_HOME 행이 필요합니다"
  tree="${main}-run-${rid}-cx-${id}-${k}"
  sha=$(cd "$main" && git rev-parse HEAD 2>/dev/null) || die2 "${U}: clause 픽스처의 워크트리에 커밋이 없습니다 — $3"
  ( cd "$main" && git worktree add -q --detach "$tree" HEAD ) >/dev/null 2>&1 \
    || die2 "${U}: clause 픽스처의 실행 트리를 만들지 못했습니다 — $tree"
  mkdir -p "$rd/clause-exec" || die2 "mkdir 실패: $rd/clause-exec"
  b="$rd/clause-exec/$id#$k"
  printf 'm-%s-%s\n' "$id" "$k" > "$b.launch"
  printf 'true\0' > "$b.argv"
  printf 'measure\n' > "$b.mark"
  rows="$WORK/$U.clause.$id.$k.rows"
  printf -- '- `종료 절 분리 시작` | 절=%s | 회차=%s | 명령=true | 명령 sha256=%s | 축2=읽기 | 실효 표면=읽기 | 결속=- | 사전 인가 행=- | 커밋=%s | 트리=- | 트리 출처=- | 대상=%s | 절단점=커밋 | 유도 절단점=커밋 | 시한=600 | 시한 끝=- | 감독 토큰=m-%s-%s | prev=@PREV@\n' \
    "$id" "$k" "$(printf 'true' | sha256)" "$sha" "$al" "$id" "$k" > "$rows"
  perl "$WORK/ledger.pl" append "$led" "$rid" "$rows" || die2 "${U}: clause 픽스처의 시작 행을 쓰지 못했습니다"
}

# run_once <labels> — one measurement of the parsed spec (`K`, `V`, `A`, `NROWS`
# of `measure_unit`) with only the argv labels given, from a fresh copy root.
# Sets `R_COUNT R_FORK R_EXEC R_SELF R_UN R_BY R_DIST` from the tally and
# `R_EL`, the seconds the measured window took.
run_once() {
  local want_labels=$1 i j label n=$NROWS cut t0 rc p
  FIX_MANIFEST=""
  ROOT=$(mktemp -d "$WORK/$U.XXXXXX") && ROOT=$(cd "$ROOT" && pwd -P) || die2 "mktemp 실패"
  EMPTY=$(mktemp -d "$WORK/$U-empty.XXXXXX") || die2 "mktemp 실패"
  NOW=$(date +%s); H=""
  local log="$WORK/$U.$NOW.$RANDOM.log" stubs in=/dev/null cwd="$ROOT" lives="" labels=$want_labels
  : > "$log"
  stubs="$log.stubs"

  # HOME is the copy root's `home`, never the measuring host's: a setting file
  # under the host's HOME (the host queue's `.config/cc-cmds/host-queue.conf`
  # among them) moved a count between the host that set a bound and the host
  # that judged it. A spec's own `env HOME` row still wins.
  mkdir -p "$ROOT/home" || die2 "${U}: HOME 디렉터리를 만들지 못했습니다"
  export HOME="$ROOT/home"
  for ((i = 0; i < n; i++)); do
    [ "${K[i]}" = env ] || continue
    if [ "${A[i]}" = @UNSET@ ]; then unset "${V[i]}"; else export "${V[i]}=$(subst "${A[i]}")"; fi
  done

  for ((i = 0; i < n; i++)); do
    if [ "${K[i]}" = twin ]; then
      [ "${V[i]}" = inflate ] || die2 "${U}: 알 수 없는 twin 동사 — ${V[i]}"
      [ "$LARGE" = 1 ] || continue
      twin_grow $(subst "${A[i]}")
      continue
    fi
    if [ "${K[i]}" = runs-twin ]; then
      [ "${V[i]}" = live ] || die2 "${U}: 알 수 없는 runs-twin 동사 — ${V[i]}"
      [ "$RUNS_PASS" = 1 ] || continue
      set -- $(subst "${A[i]}")
      { [ "$#" -eq 2 ] || { [ "$#" -eq 4 ] && [ "$3" = index ] && [ -n "$4" ]; }; } \
        && [ -n "$2" ] && [ "${2//[0-9]/}" = "" ] || die2 "${U}: runs-twin 행의 꼴이 아닙니다 — ${A[i]}"
      runs_twin_add "$1" "$2" "${4:-}"
      continue
    fi
    [ "${K[i]}" = fixture ] || continue
    set -- $(subst "${A[i]}")
    case "${V[i]}" in
      copy)
        [ -d "$RUNS/$1" ] || die2 "${U}: 픽스처 디렉터리가 없습니다 — runs/$1"
        mkdir -p "$ROOT/$2" && cp -R "$RUNS/$1/." "$ROOT/$2/" && fill_tree "$ROOT/$2" ;;
      chain) chain "$ROOT/$1" "$2" ;;
      append)
        [ -f "$RUNS/$2" ] || die2 "${U}: 픽스처 행 파일이 없습니다 — runs/$2"
        [ -f "$ROOT/$1" ] || die2 "${U}: 행을 덧붙일 원장이 없습니다 — $1"
        perl "$WORK/ledger.pl" append "$ROOT/$1" "$3" "$RUNS/$2" || die2 "${U}: 행 덧붙이기 실패 — $1" ;;
      mkdir) mkdir -p "$ROOT/$1" ;;
      chmod) chmod +x "$ROOT/$1" ;;
      live)
        live_start "$1"
        lives="$lives $LIVE_PID" ;;
      clause) clause_fixture "$1" "$2" "$3" ;;
      git)
        ( cd "$ROOT/$1" && git init -q . && git config user.email t@example.invalid \
            && git config user.name T && git add -A && git commit -qm fixture \
            && git branch -M main ) >/dev/null 2>&1 || die2 "${U}: git 픽스처 실패" ;;
      manifest) manifest_fill "$ROOT/$1"; FIX_MANIFEST="$ROOT/$1" ;;
      snapshot)
        H=$(cd "$cwd" && "$REAL_BASH" "$ORCH/gate.sh" snapshot --manifest "$ROOT/$1" --fields H 2>"$WORK/$U.snapshot.err")
        [ -n "$H" ] || { sed 's/^/  /' "$WORK/$U.snapshot.err" >&2; die2 "${U}: 스냅숏 다이제스트를 얻지 못했습니다"; } ;;
      gate)
        ( cd "$cwd" && env -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SEGMENT "$REAL_BASH" "$ORCH/gate.sh" "$@" ) \
          > "$WORK/$U.gate.$i" 2>&1 || {
          tail -n 20 "$WORK/$U.gate.$i" | sed 's/^/  /' >&2
          die2 "${U}: 준비 게이트 호출이 실패했습니다 — $*"
        } ;;
      stdin) in="$ROOT/$1" ;;
      cwd) cwd="$ROOT/$1" ;;
      *) die2 "${U}: 알 수 없는 fixture 동사 — ${V[i]}" ;;
    esac
  done

  for ((i = 0; i < n; i++)); do
    [ "${K[i]}" = mtime ] || continue
    perl -e 'my ($f, $t) = @ARGV; utime $t, $t, $f or die "utime $f: $!\n";' \
      "$ROOT/${V[i]}" "$((NOW + ${A[i]}))" || die2 "${U}: mtime 적용 실패 — ${V[i]}"
  done

  local stop="" sarg="" rfile="" rlabels="" rewrite=0
  for ((i = 0; i < n; i++)); do
    [ "${K[i]}" = stop ] || continue
    case "${V[i]}" in
      exit|stub-count|sleep-cycles) stop=${V[i]}; sarg=${A[i]} ;;
      rewrite)
        set -- ${A[i]}
        rfile="$ROOT/$1"; shift; rlabels=" $* " ;;
    esac
  done
  # The second measurement of a `minus` unit stops where the `minus` row says.
  if [ "$MINUS" = 1 ]; then
    for ((i = 0; i < n; i++)); do
      [ "${K[i]}" = minus ] || continue
      case "${V[i]}" in
        sleep-cycles|stub-count) stop=${V[i]}; sarg=${A[i]} ;;
        *) die2 "${U}: minus 행은 sleep-cycles 와 stub-count 꼴만 받습니다 — ${V[i]}" ;;
      esac
    done
  fi
  if [ -n "$rfile" ]; then
    rewrite=1
    if [ "$rlabels" != "  " ]; then
      rewrite=0
      for label in $labels; do
        case "$rlabels" in *" $label "*) rewrite=1 ;; esac
      done
    fi
  fi
  local cyc_n="" cyc_arg="" cyc_limit="" counter="$log.sleepn"
  if [ "$stop" = sleep-cycles ]; then
    set -- $sarg
    [ "$#" -eq 5 ] && [ "$2" = arg ] && [ "$4" = limit ] || die2 "${U}: sleep-cycles 꼴이 아닙니다 — $sarg"
    cyc_n=$1 cyc_arg=$3 cyc_limit=$5
    printf '0\n' > "$counter"
  fi

  build_stubs "$stubs" "$log" "$SPECD/stubs" "$ROOT/gh"
  local names pids="" p
  names=$(tr '\n' ' ' < "$SPECD/stubs")
  set -m
  for label in $labels; do
    local -a args=()
    for ((i = 0; i < n; i++)); do
      [ "${K[i]}" = argv ] && [ "${V[i]}" = "$label" ] && args[${#args[@]}]=$(subst "${A[i]}")
    done
    ( cd "$cwd" || exit 97
      unset CC_SPAWN_SELF CC_SPAWN_SLEEP_CYCLE CC_SPAWN_SLEEP_STOP CC_SPAWN_SLEEP_COUNTER
      export BASH_ENV="$ENVF" CC_SPAWN_LOG="$log" CC_SPAWN_T="$log.t" CC_SPAWN_NAMES="$names" \
        CC_SPAWN_STUBS="$stubs"
      if [ -n "$cyc_n" ]; then
        export CC_SPAWN_SLEEP_CYCLE="$cyc_arg" CC_SPAWN_SLEEP_STOP="$cyc_n" CC_SPAWN_SLEEP_COUNTER="$counter"
      fi
      PATH="$stubs:$PATH"
      exec "$REAL_BASH" "${args[@]}" ) < "$in" > "$WORK/$U.out.$label" 2> "$WORK/$U.err.$label" &
    pids="$pids $!"
  done
  set +m

  t0=$SECONDS rc=0
  case "$stop" in
    exit)
      for p in $pids; do
        while kill -0 "$p" 2>/dev/null; do
          [ $((SECONDS - t0)) -lt "$UNIT_TIMEOUT" ] || { kill_tree $pids; die2 "${U}: 끝나지 않았습니다"; }
          sleep 0.2
        done
        wait "$p"; p=$?
        [ "$p" -eq 0 ] || rc=$p
      done
      cut=$(lines_of "$log") ;;
    sleep-cycles)
      # The stub touches `<counter>.stop` on the last cycle's sleep; a target
      # that exits first, or a window longer than the spec's limit, fails the
      # measurement rather than yielding a count.
      local tick=$SECONDS alive
      while [ ! -f "$counter.stop" ]; do
        if [ "$rewrite" = 1 ] && [ "$SECONDS" -ne "$tick" ]; then
          tick=$SECONDS
          printf 'quiet %s\n' "$(date +%s)" > "$rfile"
        fi
        if [ $((SECONDS - t0)) -gt "$cyc_limit" ]; then
          kill_tree $pids
          die2 "${U}: ${labels# } 측정이 벽시계 상한 ${cyc_limit}초를 넘었습니다 (주기 $(cat "$counter")/${cyc_n})"
        fi
        alive=0
        for p in $pids; do kill -0 "$p" 2>/dev/null && alive=1; done
        if [ "$alive" = 0 ]; then
          [ -f "$counter.stop" ] && break
          for label in $labels; do
            tail -n 20 "$WORK/$U.err.$label" | sed 's/^/  /' >&2
            tail -n 20 "$WORK/$U.out.$label" | sed 's/^/  out: /' >&2
          done
          for p in $pids; do wait "$p" 2>/dev/null; printf '  종료 코드: %s\n' "$?" >&2; done
          die2 "${U}: ${labels# } 이 ${cyc_n}번째 주기 대기 전에 끝났습니다 (주기 $(cat "$counter"))"
        fi
        sleep 0.05
      done
      cut=$(awk -v w="cycle=$cyc_n" '$2 == "exec" && $3 == "sleep" && $NF == w { print NR; exit }' "$log")
      kill_tree $pids
      [ -n "$cut" ] || die2 "${U}: ${cyc_n}번째 주기 대기 줄이 기록에 없습니다"
      [ $((SECONDS - t0)) -le "$cyc_limit" ] || die2 "${U}: ${labels# } 측정이 벽시계 상한 ${cyc_limit}초를 넘었습니다" ;;
    stub-count)
      set -- $sarg
      local sname=$1 want=$2 tick=$SECONDS
      while :; do
        n=$(grep -c " exec $sname " "$log")
        [ "$n" -ge "$want" ] && break
        if [ "$rewrite" = 1 ] && [ "$SECONDS" -ne "$tick" ]; then
          tick=$SECONDS
          printf 'quiet %s\n' "$(date +%s)" > "$rfile"
        fi
        [ $((SECONDS - t0)) -lt "$UNIT_TIMEOUT" ] || { kill_tree $pids; die2 "${U}: 스텁 기록이 ${want}번에 이르지 않았습니다"; }
        sleep 0.05
      done
      cut=$(awk -v s="$sname" -v w="$want" '$2 == "exec" && $3 == s { c++; if (c == w) { print NR; exit } }' "$log")
      kill_tree $pids ;;
    *) kill_tree $pids; die2 "${U}: stop 행이 없습니다" ;;
  esac
  R_EL=$((SECONDS - t0))
  [ -z "$lives" ] || kill $lives 2>/dev/null

  for label in $labels; do
    if [ -n "${CC_MEASURE_SPAWN_SHOW:-}" ]; then
      printf '%s %s 표준 출력:\n' "$U" "$label" >&2; sed 's/^/  /' "$WORK/$U.out.$label" >&2
      printf '%s %s 표준 오류:\n' "$U" "$label" >&2; sed 's/^/  /' "$WORK/$U.err.$label" >&2
    fi
    if [ "$rc" -ne 0 ]; then
      printf '%s %s 표준 오류 끝:\n' "$U" "$label" >&2
      tail -n 20 "$WORK/$U.err.$label" | sed 's/^/  /' >&2
    fi
  done
  [ "$rc" -eq 0 ] || die2 "${U}: 대상이 종료 코드 ${rc} 로 끝났습니다"
  if [ -s "$log.gh-miss" ]; then
    sed 's/^/  /' "$log.gh-miss" >&2
    die2 "${U}: gh 스텁에 픽스처 응답이 없는 호출이 있었습니다"
  fi
  # The unit's own evidence that it ran the path its spec names: an output that
  # carries a text, a file that carries one, a file that was not written.
  for ((i = 0; i < n; i++)); do
    [ "${K[i]}" = stop ] || continue
    set -- ${A[i]}
    case "${V[i]}" in
      expect)
        label=$1; shift
        case " $labels " in *" $label "*) ;; *) continue ;; esac
        grep -qF -- "$*" "$WORK/$U.out.$label" || {
          tail -n 20 "$WORK/$U.err.$label" | sed 's/^/  /' >&2
          die2 "${U}: $label 출력에 기대한 문자열이 없습니다 — $*"
        } ;;
      file-has)
        label=$1; shift
        grep -qF -- "$*" "$ROOT/$label" 2>/dev/null || die2 "${U}: ${label} 에 기대한 문자열이 없습니다 — $*" ;;
      no-file)
        [ ! -e "$ROOT/$1" ] || die2 "${U}: 생기지 말아야 할 파일이 생겼습니다 — $1" ;;
    esac
  done

  set -- $(tally "$log" "$cut")
  R_COUNT=$1 R_FORK=$2 R_EXEC=$3 R_SELF=$4 R_UN=$5 R_BY=$6 R_DIST=$7
  R_LOG=$log R_CUT=$cut
  [ "$1" -ge 1 ] || die2 "${U}: 센 프로세스가 없습니다 — 계수 장치가 죽었습니다"
}

# measure_unit <U> — runs in a subshell; prints the unit's key=value lines.
# Under `stop each` every argv label is measured by its own `run_once` and the
# unit's values are the sums, with each label's count beside them as
# `<U>.<label>=`. A unit with a `twin` row is measured again with its ledgers
# grown, unless `--small-only`, and that measurement's lines carry the prefix
# `<U>.large`. A unit with a `runs-twin` row is measured again with its further
# live runs, unless `--no-runs-twin`, under the prefix `<U>.runs`. Every
# measured log goes to `ATTR_OUT`, as `<log> <cut>` lines, when that is set.
measure_unit() {
  U=$1
  local spec="$SPECD/$1" kind key val i n twin=0
  [ -f "$spec" ] || die2 "명세가 없습니다: $spec"

  # The unit sees only the host basics and its spec's `env` rows: a variable
  # inherited from the caller (a pipeline stage, a test runner, a shell's
  # setup) moved U11 by 5, so a count taken in one caller failed its bound in
  # another.
  for n in $(compgen -e); do
    case "$n" in PATH|HOME|TMPDIR|USER|LOGNAME|SHELL) ;; *) unset "$n" ;; esac
  done
  export CC_CMDS_AUTOPILOT_NOTIFY=off

  i=0
  while IFS=$'\t' read -r kind key val || [ -n "$kind" ]; do
    case "$kind" in ''|'#'*) continue ;; esac
    K[i]="$kind"; V[i]="$key"; A[i]="$val"; i=$((i + 1))
  done < "$spec"
  NROWS=$i

  local runs=0 minus=0
  for ((i = 0; i < NROWS; i++)); do
    [ "${K[i]}" = twin ] && twin=1
    [ "${K[i]}" = runs-twin ] && runs=1
    [ "${K[i]}" = minus ] && minus=1
  done
  MINUS_UNIT=$minus
  LARGE=0 RUNS_PASS=0
  # `--attribute-runs` splits the run-count twin measurement alone.
  if [ "$RUNS_ONLY" = 1 ]; then
    [ "$runs" = 1 ] || die2 "${U}: runs-twin 행이 없습니다"
    RUNS_PASS=1
    measure_pass "$U.runs"
    RUNS_PASS=0
    return 0
  fi
  measure_pass "$U"
  if [ "$twin" = 1 ] && [ "$SMALL_ONLY" = 0 ]; then
    LARGE=1
    measure_pass "$U.large"
    LARGE=0
  fi
  if [ "$runs" = 1 ] && [ "$NO_RUNS_TWIN" = 0 ]; then
    RUNS_PASS=1
    measure_pass "$U.runs"
    RUNS_PASS=0
  fi
}

# measure_values <prefix> — one measurement of the parsed spec into the `S_*`
# values; a `stop each` unit prints each label's count under <prefix> too.
measure_values() {
  local p=$1 i labels="" each=0 label
  S_COUNT=0 S_FORK=0 S_EXEC=0 S_SELF=0 S_UN=0 S_BY=0 S_DIST=0
  for ((i = 0; i < NROWS; i++)); do
    [ "${K[i]}" = stop ] && [ "${V[i]}" = each ] && each=1
    [ "${K[i]}" = argv ] || continue
    case " $labels " in *" ${V[i]} "*) ;; *) labels="$labels ${V[i]}" ;; esac
  done
  [ -n "$labels" ] || die2 "${U}: argv 행이 없습니다"

  if [ "$each" = 1 ]; then
    for label in $labels; do
      run_once "$label"
      [ -z "${ATTR_OUT:-}" ] || printf '%s %s\n' "$R_LOG" "$R_CUT" >> "$ATTR_OUT"
      printf '%s.%s=%s\n%s.%s.cycles-seconds=%s\n' "$p" "$label" "$R_COUNT" "$p" "$label" "$R_EL"
      S_COUNT=$((S_COUNT + R_COUNT)) S_FORK=$((S_FORK + R_FORK)) S_EXEC=$((S_EXEC + R_EXEC))
      S_SELF=$((S_SELF + R_SELF)) S_UN=$((S_UN + R_UN)) S_BY=$((S_BY + R_BY)) S_DIST=$((S_DIST + R_DIST))
    done
  else
    run_once "$labels"
    [ -z "${ATTR_OUT:-}" ] || printf '%s %s\n' "$R_LOG" "$R_CUT" >> "$ATTR_OUT"
    S_COUNT=$R_COUNT S_FORK=$R_FORK S_EXEC=$R_EXEC S_SELF=$R_SELF S_UN=$R_UN S_BY=$R_BY S_DIST=$R_DIST
  fi
}

# measure_pass <prefix> — one measurement of the parsed spec, its lines under
# <prefix>. A `minus` unit is measured twice and prints the differences, but
# for `.bypass`; the attribution of such a unit splits its first measurement
# only.
measure_pass() {
  local p=$1 a
  MINUS=0
  measure_values "$p"
  if [ "$MINUS_UNIT" = 1 ]; then
    set -- "$S_COUNT" "$S_FORK" "$S_EXEC" "$S_SELF" "$S_UN" "$S_BY" "$S_DIST"
    a=${ATTR_OUT:-}
    ATTR_OUT="" MINUS=1
    measure_values "$p"
    ATTR_OUT=$a MINUS=0
    printf '%s.minuend=%s\n%s.subtrahend=%s\n' "$p" "$1" "$p" "$S_COUNT"
    S_COUNT=$(($1 - S_COUNT)) S_FORK=$(($2 - S_FORK)) S_EXEC=$(($3 - S_EXEC)) S_SELF=$(($4 - S_SELF))
    # The bypass stays the first measurement's own: a missed process is a
    # defect whether or not the shorter measurement missed it too.
    S_UN=$(($5 - S_UN)) S_BY=$6 S_DIST=$(($7 - S_DIST))
  fi
  printf '%s=%s\n%s.fork=%s\n%s.exec=%s\n%s.self=%s\n%s.unattributed=%s\n%s.bypass=%s\n%s.distinct=%s\n' \
    "$p" "$S_COUNT" "$p" "$S_FORK" "$p" "$S_EXEC" "$p" "$S_SELF" "$p" "$S_UN" "$p" "$S_BY" "$p" "$S_DIST"
}

# attribute <U> — the unit's count split by where each process was started:
# `attr <U> <file> <function> <count>` lines, largest first. A subshell entry
# line names the innermost function the trap saw; a stub line takes the
# function of the call line it pairs with, as `tally` pairs them, and an
# unpaired one is `(unpaired)`. A function maps to the orchestrator or hook
# file that defines it (the tokenizer's `D` records); `main` is a script's top
# level and a name no file defines is `(other)`. Only the unit's first
# measurement is split, from the same log and cut as its count; under
# `--attribute-runs` it is the run-count twin measurement instead, so the two
# tables side by side say which file and function the added runs cost.
attribute() {
  local u=$1 logs
  ATTR_OUT="$WORK/attr.$u"; : > "$ATTR_OUT"
  SMALL_ONLY=1
  [ "$RUNS_ONLY" = 1 ] || NO_RUNS_TWIN=1
  ( measure_unit "$u" ) > "$WORK/attr.$u.values" || exit 2
  ( cd "$REPO" && find plugins/cc-cmds/orchestrator plugins/cc-cmds/hooks tests/fixtures/measure-spawn-count/runs \
      -type f -name '*.sh' ! -name 'test-*' ) | LC_ALL=C sort |
    while IFS= read -r f; do
      LC_ALL=C awk -f "$WORK/extract.awk" "$REPO/$f" | awk -F'\t' -v f="$f" '$1 == "D" { print $3 "\t" f }'
    done > "$WORK/attr.defs"
  while read -r logs cut; do
    head -n "$cut" "$logs"
  done < "$ATTR_OUT" | awk -v u="$u" -v defs="$WORK/attr.defs" '
    BEGIN { while ((getline l < defs) > 0) { split(l, a, "\t"); if (!(a[1] in file)) file[a[1]] = a[2] } }
    function where(fn) { if (fn == "main") return "(main)"; return (fn in file) ? file[fn] : "(other)" }
    $2 == "call" { k = $1 SUBSEP $3; q[k]++; fq[k, q[k]] = $4; hd[k]++; next }
    $2 == "fork" { c[where($3) "\t" $3]++; next }
    $2 == "exec" {
      self = 0; for (i = 5; i <= NF; i++) if ($i == "self") self = 1
      pp = $4; sub(/^ppid=/, "", pp); fn = ""
      k = $1 SUBSEP $3; k2 = pp SUBSEP $3
      if (q[k] > 0) { fn = fq[k, hd[k] - q[k] + 1]; q[k]-- }
      else if (q[k2] > 0) { fn = fq[k2, hd[k2] - q[k2] + 1]; q[k2]-- }
      if (self) next
      if (fn == "") c["(unpaired)\t" $3]++; else c[where(fn) "\t" fn]++
    }
    END { for (x in c) print "attr\t" u "\t" x "\t" c[x] }' | LC_ALL=C sort -t "$(printf '\t')" -k5,5nr -k3,3 -k4,4
}

# attribution_table — rewrites attribution.tsv. For each unit whose bound is
# lowered (every unit but U2, U4, U9 and U10), a `file` row per source file
# with the sum of its functions, then the unit's `attr` rows. The `summary`
# rows already in the file are kept after them: they record how each bound was
# measured, which the tool does not know. A unit's summary row holds the slice
# that owns the bound in the `file` column; in the `function` column its bound,
# the tree and the host it was measured on, the three repeated counts, the
# count with four live runs and, for a unit left out of the run-count twin,
# why; and in the `count` column whether the run-count twin holds (`성립`) or
# not. A row whose unit is `메모` records one measurement no bound holds: its
# text in the `function` column and its result in the `count` column.
attribution_table() {
  local u tab keep
  tab=$(printf '\t')
  keep="$WORK/attribution.summary"
  if [ -f "$ATTRIBUTION" ]; then grep "^summary$tab" "$ATTRIBUTION" > "$keep"; else : > "$keep"; fi
  {
    printf 'kind\tunit\tfile\tfunction\tcount\n'
    for u in U1 U3 U5 U6 U7 U8 U11 U12 U13 U14 U15 U16 U17 U18 U19 U20 U21 U22; do
      ( attribute "$u" ) > "$WORK/attribution.$u" || exit 2
      awk -F'\t' '{ s[$3] += $5 } END { for (f in s) print "file\t" $2 "\t" f "\t-\t" s[f] }' "$WORK/attribution.$u" |
        LC_ALL=C sort -t "$tab" -k5,5nr -k3,3
      cat "$WORK/attribution.$u"
    done
    cat "$keep"
  } > "$WORK/attribution.new" || exit 2
  mv "$WORK/attribution.new" "$ATTRIBUTION"
}

run_units() {
  local u
  for u in "$@"; do
    ( measure_unit "$u" ) || exit 2
  done
}

# The baseline holds each unit's count on its committed fixtures; a twin's
# and a run-count twin's measurements are asserted by the test, not recorded
# here.
baseline_table() {
  local units t
  SMALL_ONLY=1 NO_RUNS_TWIN=1
  units=$(run_units $UNITS) || exit 2
  printf 'kind\tkey\tvalue\n'
  for t in $UNITS; do
    printf 'unit\t%s\t%s\n' "$t" "$(printf '%s\n' "$units" | sed -n "s/^$t=//p")"
  done
  for t in $TARGETS; do
    printf 'abspath\t%s\t%s\n' "$t" "$(abspath_count "$t")"
  done
  for t in $TARGETS; do
    printf 'pipeline\t%s\t%s\n' "$t" "$(pipeline_count "$t")"
  done
  cond_rows
}

# A fixture file git ignores is hashed into `fixture` and copied by a spec
# here, but never reaches a commit: every other tree then measures without it
# and its test skips every run assertion. Refuse such a file wherever the
# fixtures are read. A tree with no `.git` (an archive) has nothing to
# compare; a git that fails inside a repository stops the tool, since an empty
# answer from it would read as "nothing ignored".
ignored_fixtures() {
  ( cd "$REPO" || exit 1
    [ -e .git ] || exit 0
    git ls-files --others --ignored --exclude-standard --directory -- tests/fixtures/measure-spawn-count/runs )
}
case "$MODE" in
  cond|unit|attribute|attribution|all|baseline|reproduce)
    IGN=$(ignored_fixtures) || die2 "무시된 픽스처를 git 으로 확인하지 못했습니다"
    [ -z "$IGN" ] || die2 "git 이 무시하는 픽스처가 있어 커밋된 트리에서 재현되지 않습니다 — $(printf '%s' "$IGN" | tr '\n' ' ')" ;;
esac

FP0=$(fixture_bytes all | sha256)
check_fixture() {
  [ "$(fixture_bytes all | sha256)" = "$FP0" ] || die2 "측정 뒤 커밋된 픽스처가 바뀌었습니다"
}

case "$MODE" in
  unit|attribute|attribution|calibrate|all|baseline|reproduce) warn_script_stubs ;;
esac

case "$MODE" in
  static) static_report ;;
  names) all_names ;;
  extract) extract "$ONE" ;;
  pipeline) pipeline_count "$ONE" ;;
  calibrate) calibrate ;;
  cond) cond_rows ;;
  unit) run_units "$ONE" || exit 2; check_fixture ;;
  attribute) attribute "$ONE" || exit 2; check_fixture ;;
  attribution) attribution_table || exit 2; check_fixture ;;
  all) static_report; calibrate; run_units $UNITS || exit 2; check_fixture ;;
  baseline) baseline_table || exit 2; check_fixture ;;
  reproduce)
    baseline_table > "$WORK/baseline.now" || exit 2
    check_fixture
    if cmp -s "$WORK/baseline.now" "$BASELINE"; then
      printf 'reproduce=same\n'
    else
      diff "$BASELINE" "$WORK/baseline.now" | sed 's/^/  /' >&2
      printf 'reproduce=different\n'
      exit 1
    fi ;;
esac
exit 0
