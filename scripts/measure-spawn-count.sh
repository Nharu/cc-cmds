#!/usr/bin/env bash
# Measure how many processes the resident orchestrator scripts spawn per unit
# of work, and count the exec sites in their source that no PATH stub can see.
#
# THE METRIC IS A PROCESS COUNT, NOT A DURATION, for the reason
# `measure-gate-cost.sh` gives: a count is a function of the input, so a slice's
# effect is an integer rather than a percentage with an error bar. This tool
# widens that apparatus from the gate's read paths to the units of resident
# work, one spec each (U1 … U69): one full watch pass, a minute of the quiet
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
# wait between two shifts. U23 on measure what an idle run or session costs,
# each spec's first line saying which part: a turn of the host queue's wait
# held by the slots, by the load and past its minute (U23–U25), of the cache
# keepalive hook (U26) and of the fleet's observer child (U27), one base-branch
# check by runs, check runs, colour and pairs (U28–U32), a quiet turn of the
# relay's wait on each kind of member without and with the observer's FIFO
# (U33–U47), a turn that derives its wait set again (U48–U55), one that samples
# the load (U56) and one that runs a confirmation command (U57), the two
# screens of a session in each of its states (U58–U62), the relay's quiet turns
# without and with the FIFO and its deriving turn on a merge turn another run
# holds (U63–U65) and on a push held for the account's job budget (U66–U68), and
# one count of that account's jobs, the remote read and the new count given out
# once more (U69).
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
# … `U69`, three tab-separated columns `kind key value`:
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
#   minus    KIND ARGS       `sleep-cycles <n> arg <v> limit <s>`,
#                            `pause-cycles <n> [arg <v>] limit <s>` or
#                            `stub-count <name> <n>`, the forms of `stop`. A
#                            unit with this row is measured a second time with
#                            the row's stop in place of its own, and every
#                            value it prints is
#                            the first measurement less the second: a unit
#                            stopped at its second cycle less the same unit
#                            stopped at its first is the cost of one turn of
#                            its loop. The two are printed as `<U>.minuend=`
#                            and `<U>.subtrahend=` besides. When both rows are
#                            `pause-cycles` and differ in <n> alone, the unit
#                            runs once and the two counts are cut from that one
#                            log, each at its own pause.
#   include  PATH            the rows of `runs/<PATH>`, in this row's place: the
#                            part several units share. An included file holds no
#                            `include` row, and a `twin`, `runs-twin` or
#                            `minus` row stays in the unit's own file.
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
#                            <s> seconds. `pause-cycles <n> [arg <v>] limit <s>`
#                            is the same with a pause as the cycle: a `sleep`
#                            call, or a `read` given `-t`, whose value is
#                            exactly <v>, any value when `arg` is left out. The
#                            loop stops at the same turn whichever of the two it
#                            pauses with, and a turn that starts no process
#                            measures 0. `each` measures every argv label on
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
#   bash scripts/measure-spawn-count.sh --jobs 1        with any mode that measures
#                                                      several units: how many are
#                                                      measured side by side (3)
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
#   bash scripts/measure-spawn-count.sh --loops F…      the `while` and `until` loops
#                                                      of the files that pause, as
#                                                      `<file> <function>` lines
#   bash scripts/measure-spawn-count.sh --calibrate     the six-process calibration
#                                                      and the two pipeline lines
#   bash scripts/measure-spawn-count.sh --cond          the seven measuring conditions
#   bash scripts/measure-spawn-count.sh --baseline      the baseline table on stdout
#   bash scripts/measure-spawn-count.sh --reproduce     re-measure and compare with
#                                                      baseline.tsv byte for byte
#   bash scripts/measure-spawn-count.sh --increment     what one more idle session
#                                                      and one more idle run add,
#                                                      in processes a second, one
#                                                      line for each state
#   bash scripts/measure-spawn-count.sh --increment --counts F
#                                                      the same sums over the counts
#                                                      of F (`U<n> <count>` lines),
#                                                      nothing measured
#   bash scripts/measure-spawn-count.sh --increment --sources D
#                                                      the intervals read from the
#                                                      scripts under D
#
# THE INCREMENT of a state is the sum, over what the state keeps running, of a
# unit's count divided by the seconds between two such turns. The line is
# `increment.<state>=<per second> cap=<1|5>`: one session may add 1 a second and
# one run 5, and a sum equal to its cap holds. A line whose cap is `-` is
# printed and not judged. The sums are whole numbers of processes in 1000
# seconds, each part rounded up. A unit's main shell is not in its count, so a
# part that starts a script each turn adds one for each script.
#
# The states of a run are what it waits for, whether the observer's FIFO wakes
# its relay (`fifo`, `no-fifo`) and who started it (`seat`, `fleet`). The parts:
#
#   watchers   the watch, checks and feed scripts, 36 a turn of their INTERVAL
#   relay      a quiet turn each poll, or each longest FIFO wait, and the wait set
#              derived again each GATE_RELAY_DERIVE_MAX_SECONDS; a push check held
#              for the load adds its samples, a confirmation its command and
#              three derivations each poll in place of the timed one, and a push
#              held for the job budget its counts; a wait for a merge turn polls
#              with the FIFO too, since the run that holds it does not wake it
#   queue      one load reading each poll, the minute's line, and the keepalive
#              hook of the stage that waits
#   supervisor 0.18 a second for a live stage
#   fleet      one base-branch check each FLEET_MASTER_INTERVAL_SECONDS and the
#              observer child's own turns; neither for a run the observer
#              daemon has taken over, printed as `fleet.daemon`
#
# A session's are the two screens drawn each refresh and the observer's facts
# computed again. Intervals are read from the scripts that hold them, and one
# that cannot be read is exit 2. Three constants may be absent, and the sum
# then uses what the scripts do without them: FACTS_RECOMPUTE_MAX_S (facts
# computed each 60 seconds, a finished or long-idle run's screens drawn without
# them), GATE_RELAY_DERIVE_MAX_SECONDS (derived every turn) and
# FLEET_MASTER_WATCH_TICK_SECONDS (1 second). A misspelt name therefore reads
# high, never low.
#
# `--increment` puts `/bin` first on PATH and starts itself again under
# `/bin/bash`, the bash the sessions run; any other bash than 3.2, or a system
# that is not Darwin, is exit 2.
#
# Exit codes:
#   0  measured (for --reproduce: identical to baseline.tsv; for --increment:
#      every judged state within its cap)
#   1  --reproduce measured something different from baseline.tsv, or
#      --increment a state over its cap
#   2  usage error, an --increment host, count or interval that cannot be used,
#      a unit that did not run as its spec says, a measurement longer than its
#      spec's wall-clock limit, a fixture changed by measuring, a fixture file
#      git ignores (one no commit carries), or a file --loops cannot read
#      through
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
UNITS="U1 U2 U3 U4 U5 U6 U7 U8 U9 U10 U11 U12 U13 U14 U15 U16 U17 U18 U19 U20 U21 U22 U23 U24 U25 U26 U27 U28 U29 U30 U31 U32 U33 U34 U35 U36 U37 U38 U39 U40 U41 U42 U43 U44 U45 U46 U47 U48 U49 U50 U51 U52 U53 U54 U55 U56 U57 U58 U59 U60 U61 U62 U63 U64 U65 U66 U67 U68 U69"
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
# same, and the suite fails it. The four `pause-*` specs are the positive
# control of `pause-cycles`, all of one loop (`runs/pause-control/loop.sh`)
# measured from its first pause to its third: `pause-sleep` and `pause-read`
# pause with `sleep 1` and with `read -t 1` on an unlinked FIFO and do nothing
# else, so they count 2 and 0; the `-work` two run `cat` twice a turn besides
# and count 6 and 4. A stop that ended the two forms at different turns, or
# counted one pause twice, gives other numbers.
EXTRA_UNITS="U21-fifo runs-control pause-sleep pause-read pause-sleep-work pause-read-work"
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

MODE=all ONE="" SMALL_ONLY=0 NO_RUNS_TWIN=0 RUNS_ONLY=0 JOBS=3
INC_COUNTS="" INC_SOURCES=""
ARGS=("$@")
while [ "$#" -gt 0 ]; do
  case "$1" in
    --unit) [ "$#" -ge 2 ] || die2 "--unit 에 단위가 없습니다"; MODE=unit; ONE=$2; shift 2 ;;
    --attribute) [ "$#" -ge 2 ] || die2 "--attribute 에 단위가 없습니다"; MODE=attribute; ONE=$2; shift 2 ;;
    --attribute-runs) [ "$#" -ge 2 ] || die2 "--attribute-runs 에 단위가 없습니다"; MODE=attribute; ONE=$2; RUNS_ONLY=1; shift 2 ;;
    --attribution) MODE=attribution; shift ;;
    --small-only) SMALL_ONLY=1; shift ;;
    --no-runs-twin) NO_RUNS_TWIN=1; shift ;;
    --jobs)
      case "${2:-}" in ''|0*|*[!0-9]*) die2 "--jobs 에 1 이상의 정수가 없습니다" ;; esac
      JOBS=$2; shift 2 ;;
    --static) MODE=static; shift ;;
    --names) MODE=names; shift ;;
    --extract) [ "$#" -ge 2 ] || die2 "--extract 에 파일이 없습니다"; MODE=extract; ONE=$2; shift 2 ;;
    --pipeline) [ "$#" -ge 2 ] || die2 "--pipeline 에 파일이 없습니다"; MODE=pipeline; ONE=$2; shift 2 ;;
    --loops) [ "$#" -ge 2 ] || die2 "--loops 에 파일이 없습니다"; MODE=loops; shift; LOOP_FILES=("$@"); shift "$#" ;;
    --calibrate) MODE=calibrate; shift ;;
    --cond) MODE=cond; shift ;;
    --baseline) MODE=baseline; shift ;;
    --reproduce) MODE=reproduce; shift ;;
    --increment) MODE=increment; shift ;;
    --counts) [ "$#" -ge 2 ] && [ -f "$2" ] || die2 "--counts 에 셈 파일이 없습니다"; INC_COUNTS=$2; shift 2 ;;
    --sources) [ "$#" -ge 2 ] && [ -d "$2" ] || die2 "--sources 에 디렉터리가 없습니다"; INC_SOURCES=$2; shift 2 ;;
    -h|--help) sed -n '2,/^set -uo/p' "$0" | sed '$d'; exit 0 ;;
    *) die2 "알 수 없는 인자: $1" ;;
  esac
done
if [ "$MODE" = unit ] || [ "$MODE" = attribute ]; then
  case " $UNITS $EXTRA_UNITS " in *" $ONE "*) ;; *) die2 "알 수 없는 단위: $ONE" ;; esac
fi
[ "$MODE" = increment ] || [ -z "$INC_COUNTS$INC_SOURCES" ] || die2 "--counts 와 --sources 는 --increment 와만 씁니다"

# The increment is a number about sessions, and theirs is the system bash. The
# mark in the environment keeps a host whose `/bin/bash` is another version from
# starting itself again for ever; it is dropped before anything is measured.
if [ "$MODE" = increment ]; then
  if [ -z "${CC_MEASURE_INCREMENT_AGAIN:-}" ] && [ -x /bin/bash ]; then
    PATH="/bin:$PATH" CC_MEASURE_INCREMENT_AGAIN=1 exec /bin/bash "$0" "${ARGS[@]}"
  fi
  unset CC_MEASURE_INCREMENT_AGAIN
  [ "$(uname -s)" = Darwin ] || die2 "증가분은 Darwin 에서만 셉니다 — 지금 $(uname -s)"
  case "$BASH_VERSION" in 3.2.*) ;; *) die2 "증가분은 bash 3.2 로만 셉니다 — 지금 $BASH_VERSION" ;; esac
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
#   K <line> <word>            a word that opens or closes a loop or a brace
#                              group: while, until, for, select, done, { or }
#   T <line>                   the last command is a `read` and has a `-t` option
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
  PAT[sp] = 0; PB[sp] = 0; CD[sp] = 0; CW[sp] = 0; XB[sp] = 0; FN[sp] = 0; CO[sp] = 0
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
    if (w ~ /^(while|until|for|select|done|\{|\})$/) print "K\t" NR "\t" w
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
  # After a `|` inside a pattern, `esac` is a pattern word and not the end.
  if (PAT[k]) { if (!q && w == "esac" && !PB[k]) { CD[k]--; PAT[k] = 0; CP[k] = 0; EC[k] = 1 } return }
  if (XB[k]) { if (!q && w == "]]") XB[k] = 0; return }
  if (!CP[k]) { if (LW[k] == "read" && pre ~ /^-[A-Za-z]*t/) print "T\t" NR; return }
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
      if (PAT[i]) { fin(i); PAT[i] = 0; PB[i] = 0; CP[i] = 1; pelem(i); j++; continue }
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
      if (PAT[i]) { fin(i); PB[i] = 1; j++; continue }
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
# path is read from the repository root, an absolute one as it is. It reads bytes:
# in a UTF-8 locale the macOS awk stops at a character it cannot convert, and
# the records after that line would be missing from every count. The records are
# kept in the scratch directory, so a file asked for again is not read again.
extract() {
  local p=$REPO/$1 kept="$WORK/records.${1//\//%}"
  case "$1" in /*) p=$1 ;; esac
  if [ ! -f "$kept" ]; then
    LC_ALL=C awk -f "$WORK/extract.awk" "$p" > "$kept.part" && mv "$kept.part" "$kept" || return 1
  fi
  LC_ALL=C awk -v f="$1" -F'\t' 'BEGIN { OFS = "\t" } { print f, $0 }' "$kept"
}

# The function names every orchestrator and hook file defines: a word that is
# one of them is a function call wherever it is defined, since the targets
# source each other's libraries. The suites (`test-*.sh`) are left out: they
# define stand-ins named like real commands, and no target sources them.
DEFS=""
static_defs() {
  local f
  [ -n "$DEFS" ] && return 0
  DEFS=" $( ( cd "$REPO" && find plugins/cc-cmds/orchestrator plugins/cc-cmds/hooks plugins/cc-cmds/hostq -type f -name '*.sh' ! -name 'test-*' ) | LC_ALL=C sort |
    while IFS= read -r f; do extract "$f"; done |
    LC_ALL=C awk -F'\t' '$2 == "D" { print $4 }' | LC_ALL=C sort -u | tr '\n' ' ') "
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

# wait_loops <file>... — each `while` or `until` loop that pauses, as a `<file>
# <function>` line, once for each function. A pause is a `sleep` or a `read`
# with `-t`, and belongs to the innermost `while` or `until` around it, a `for`
# between the two passed through. A loop that calls a function of its own file
# pauses too when that function pauses outside any loop of its own. The function
# is the outermost one around the loop, `(main)` when there is none. A file
# whose loops and braces do not pair is an error, not an empty answer.
wait_loops() {
  local f p
  for f in "$@"; do
    p=$REPO/$f
    case "$f" in /*) p=$f ;; esac
    [ -f "$p" ] || die2 "--loops 의 파일이 없습니다 — $f"
    extract "$f" | LC_ALL=C awk -F'\t' -v f="$f" '
      function loop(   k) { for (k = sp; k > 0; k--) { if (S[k] == "loop") return I[k]; if (S[k] == "fn") return 0 } return 0 }
      function inner(   k) { for (k = sp; k > 0; k--) if (S[k] == "fn") return I[k]; return "" }
      function outer(   k) { for (k = 1; k <= sp; k++) if (S[k] == "fn") return I[k]; return "(main)" }
      function pause(   l) { l = loop(); if (l) hit[l] = 1; else if (inner() != "") pauses[inner()] = 1 }
      function shut(kind) {
        if (sp == 0 || (kind == "brace") != (S[sp] == "fn" || S[sp] == "brace")) { broken = $3; exit }
        sp--
      }
      $2 == "D" { name = $4; next }
      $2 == "K" {
        if ($4 == "{") { sp++; S[sp] = (name != "") ? "fn" : "brace"; I[sp] = name }
        else if ($4 == "}") shut("brace")
        else if ($4 == "done") shut("loop")
        else if ($4 == "for" || $4 == "select") { sp++; S[sp] = "for" }
        else { sp++; S[sp] = "loop"; I[sp] = ++loops; at[loops] = outer() }
        name = ""; next
      }
      $2 == "T" { pause(); next }
      $2 == "C" {
        name = ""
        if ($4 ~ /^(\/.*\/)?sleep$/) pause()
        else if (loop()) { calls++; from[calls] = loop(); to[calls] = $4 }
      }
      END {
        if (!broken && sp > 0) broken = "끝"
        if (broken) { print f ": 짝이 맞지 않는 루프나 중괄호 — 줄 " broken > "/dev/stderr"; exit 1 }
        for (k = 1; k <= calls; k++) if (to[k] in pauses) hit[from[k]] = 1
        for (k = 1; k <= loops; k++) if ((k in hit) && !(at[k] in seen)) { seen[at[k]] = 1; print f "\t" at[k] }
      }' || die2 "$f 의 루프를 읽지 못했습니다"
  done
}

static_report() {
  local t out lines
  # Asked for here, because `path_names` runs in a subshell and what it sets there
  # is gone for the next target.
  static_defs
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
trap '[ -n "$__mscx_in" ] || { __mscx_in=1; [ -z "$CC_SPAWN_STUBS" ] || case $PATH in "$CC_SPAWN_STUBS":*) ;; *) PATH="$CC_SPAWN_STUBS:$PATH" ;; esac; if [ "$BASH_SUBSHELL" != "$__mscx_last" ]; then __mscx_last=$BASH_SUBSHELL; __mscx_s=$(/bin/sh -c "/bin/ps -o ppid= -p \$PPID") || :; __mscx_pid=${__mscx_s// /}; echo "$__mscx_pid fork ${FUNCNAME[*]:-main}" >> "$CC_SPAWN_LOG"; export CC_SPAWN_SELF=$__mscx_pid; fi; __mscx_c=$BASH_COMMAND; __mscx_w=; while [ -n "$__mscx_c" ]; do __mscx_w=${__mscx_c%%[[:space:]]*}; case $__mscx_w in [A-Za-z_]*=*\$\(*|[A-Za-z_]*=*\`*) __mscx_c=; __mscx_w= ;; [A-Za-z_]*=\"*\"|[A-Za-z_]*="$__mscx_q"*"$__mscx_q") __mscx_c=${__mscx_c#"$__mscx_w"}; __mscx_c=${__mscx_c#"${__mscx_c%%[![:space:]]*}"}; __mscx_w= ;; [A-Za-z_]*=*\"*|[A-Za-z_]*=*"$__mscx_q"*) __mscx_c=; __mscx_w= ;; [A-Za-z_]*=*|exec|command) __mscx_c=${__mscx_c#"$__mscx_w"}; __mscx_c=${__mscx_c#"${__mscx_c%%[![:space:]]*}"}; __mscx_w= ;; *) break ;; esac; done; case "$__mscx_w" in "") ;; *) case " $CC_SPAWN_NAMES " in *" $__mscx_w "*) type -t "$__mscx_w" > "$CC_SPAWN_T.$__mscx_pid" 2>/dev/null || :; __mscx_t=; read -r __mscx_t < "$CC_SPAWN_T.$__mscx_pid" || :; [ "$__mscx_t" != file ] || echo "$__mscx_pid call $__mscx_w ${FUNCNAME[*]:-main}" >> "$CC_SPAWN_LOG" ;; esac ;; esac; [ -z "${CC_SPAWN_PAUSE:-}" ] || { [ -z "${__mscx_r:-}" ] || [ "${FUNCNAME[0]:-}" = read ] || { unset -f read; __mscx_r=; }; __mscx_v=; [ "$__mscx_w" != read ] || [ "${FUNCNAME[0]:-}" = read ] || case " $__mscx_c " in *" -t "*) __mscx_v=${__mscx_c#* -t }; __mscx_v=${__mscx_v#"${__mscx_v%%[![:space:]]*}"} ;; *" -t"*) __mscx_v=${__mscx_c#* -t} ;; *" -"[ers]"t "*|*" -"[ers][ers]"t "*) __mscx_v=${__mscx_c#* -*t } ;; esac; __mscx_v=${__mscx_v%%[[:space:]]*}; case "$__mscx_v" in ""|*\`*|*\$\(*) ;; *) eval "__mscx_v=$__mscx_v" || :; if [ -z "$CC_SPAWN_SLEEP_CYCLE" ] || [ "$__mscx_v" = "$CC_SPAWN_SLEEP_CYCLE" ]; then __mscx_k=0; builtin read -r __mscx_k < "$CC_SPAWN_SLEEP_COUNTER" || :; __mscx_k=$((__mscx_k + 1)); echo "$__mscx_k" > "$CC_SPAWN_SLEEP_COUNTER"; echo "$__mscx_pid pause read arg=$__mscx_v cycle=$__mscx_k" >> "$CC_SPAWN_LOG"; __mscx_r=1; if [ "$__mscx_k" -ge "$CC_SPAWN_SLEEP_STOP" ]; then : > "$CC_SPAWN_SLEEP_COUNTER.stop"; read() { /bin/sleep 86400; }; else read() { return 1; }; fi; fi ;; esac; }; __mscx_in=; }; :' DEBUG
ENVEOF
# THE LAST PART OF THE TRAP COUNTS A `read` GIVEN `-t` AS A PAUSE, only while
# `CC_SPAWN_PAUSE` is set (a `pause-cycles` stop). It takes the timeout's value
# from the command's text, evaluated in the target's own scope so `-t "$1"`
# reads as the target will read it, bumps the counter the `sleep` stub bumps
# and writes a `pause` line, which is no process and which no tally counts. The
# read itself is answered by a function of the same name the trap defines for
# that one command: status 1, a timeout's status on bash 3.2, at once; on the
# last cycle it blocks. Bash runs the trap again on entering that function, with
# the same command text, and that second run counts nothing. The next command's
# trap removes the function. All of it
# is builtins, so a loop that pauses on `read -t` alone counts 0. A `read` run
# through `builtin` or `command`, or whose timeout holds a command
# substitution, is not answered and waits its own time.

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
# With `CC_SPAWN_PAUSE` set and `CC_SPAWN_SLEEP_CYCLE` empty, every call is a
# cycle whatever its arguments are.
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
          printf 'c=${CC_SPAWN_SLEEP_CYCLE:-}; [ -n "$c" ] || [ -z "${CC_SPAWN_PAUSE:-}" ] || c=$*\n'
          printf 'if [ -n "$c" ] && [ "$*" = "$c" ]; then\n'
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

# cycle_line <log> <n> — the number of the line the <n>th cycle's pause wrote.
cycle_line() {
  awk -v w="cycle=$2" '(($2 == "exec" && $3 == "sleep") || $2 == "pause") && $NF == w { print NR; exit }' "$1"
}

# calibrate_run <dir> <script> — one traced run of a calibration script with
# the stubs of <dir>, into a log emptied first: the stubs write `<dir>/log`.
calibrate_run() {
  local d=$1 log="$1/log"
  : > "$log"
  ( unset CC_SPAWN_SELF CC_SPAWN_SLEEP_CYCLE CC_SPAWN_PAUSE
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

# mode_rewrite <file> — the `rewrite` row's fresh `quiet <epoch>` line, renamed
# into place. A write in place empties the file first, and a target that reads
# it in that moment takes the run for a working one and makes one more full
# pass, so a busy host would read a larger count.
mode_rewrite() {
  printf 'quiet %s\n' "$(date +%s)" > "$WORK/$U.mode" && mv -f "$WORK/$U.mode" "$1"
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
      exit|stub-count|sleep-cycles|pause-cycles) stop=${V[i]}; sarg=${A[i]} ;;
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
        sleep-cycles|pause-cycles|stub-count) stop=${V[i]}; sarg=${A[i]} ;;
        *) die2 "${U}: minus 행은 sleep-cycles, pause-cycles, stub-count 꼴만 받습니다 — ${V[i]}" ;;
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
  local cyc_n="" cyc_arg="" cyc_limit="" counter="$log.sleepn" pause=""
  case "$stop" in
    sleep-cycles)
      set -- $sarg
      [ "$#" -eq 5 ] && [ "$2" = arg ] && [ "$4" = limit ] || die2 "${U}: sleep-cycles 꼴이 아닙니다 — $sarg"
      cyc_n=$1 cyc_arg=$3 cyc_limit=$5
      printf '0\n' > "$counter" ;;
    pause-cycles)
      set -- $sarg
      if [ "$#" -eq 5 ] && [ "$2" = arg ] && [ "$4" = limit ]; then
        cyc_arg=$3 cyc_limit=$5
      elif [ "$#" -eq 3 ] && [ "$2" = limit ]; then
        cyc_limit=$3
      else
        die2 "${U}: pause-cycles 꼴이 아닙니다 — $sarg"
      fi
      cyc_n=$1 pause=1
      printf '0\n' > "$counter" ;;
  esac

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
      unset CC_SPAWN_SELF CC_SPAWN_SLEEP_CYCLE CC_SPAWN_SLEEP_STOP CC_SPAWN_SLEEP_COUNTER CC_SPAWN_PAUSE
      export BASH_ENV="$ENVF" CC_SPAWN_LOG="$log" CC_SPAWN_T="$log.t" CC_SPAWN_NAMES="$names" \
        CC_SPAWN_STUBS="$stubs"
      if [ -n "$cyc_n" ]; then
        export CC_SPAWN_SLEEP_CYCLE="$cyc_arg" CC_SPAWN_SLEEP_STOP="$cyc_n" CC_SPAWN_SLEEP_COUNTER="$counter"
      fi
      [ -z "$pause" ] || export CC_SPAWN_PAUSE=1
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
    sleep-cycles|pause-cycles)
      # The stub touches `<counter>.stop` on the last cycle's sleep (the trap
      # does, for the last cycle's `read -t`); a target
      # that exits first, or a window longer than the spec's limit, fails the
      # measurement rather than yielding a count.
      local tick=$SECONDS alive
      while [ ! -f "$counter.stop" ]; do
        if [ "$rewrite" = 1 ] && [ "$SECONDS" -ne "$tick" ]; then
          tick=$SECONDS
          mode_rewrite "$rfile"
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
      cut=$(cycle_line "$log" "$cyc_n")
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
          mode_rewrite "$rfile"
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
  if [ -n "$ONE_LOG" ]; then
    cut=$(cycle_line "$log" "$ONE_LOG")
    [ -n "$cut" ] || die2 "${U}: ${ONE_LOG}번째 주기 대기 줄이 기록에 없습니다"
    L_VALUES=$(tally "$log" "$cut")
  fi
  set -- "$R_COUNT"
  # A `pause-cycles` measurement may hold no process at all: its own cut line,
  # found above, is the evidence that the apparatus was alive.
  [ "$1" -ge 1 ] || [ "$stop" = pause-cycles ] || die2 "${U}: 센 프로세스가 없습니다 — 계수 장치가 죽었습니다"
}

# spec_rows <file> <includes allowed> — the rows of a spec file appended to `K`,
# `V` and `A`, `NROWS` of them, an `include` row replaced by the rows it names.
spec_rows() {
  local file=$1 allow=$2 kind key val
  [ -f "$file" ] || die2 "${U}: 명세 파일이 없습니다 — $file"
  while IFS=$'\t' read -r kind key val <&3 || [ -n "$kind" ]; do
    case "$kind" in
      ''|'#'*) continue ;;
      include)
        [ "$allow" = 1 ] || die2 "${U}: include 한 파일은 다시 include 할 수 없습니다 — $file"
        case "$key" in ''|/*|*..*|spec/*) die2 "${U}: include 경로의 꼴이 아닙니다 — $key" ;; esac
        spec_rows "$RUNS/$key" 0 3<&-
        continue ;;
    esac
    K[NROWS]="$kind"; V[NROWS]="$key"; A[NROWS]="$val"; NROWS=$((NROWS + 1))
  done 3< "$file"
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

  NROWS=0
  spec_rows "$spec" 1

  local runs=0 minus=0 more="" less=""
  for ((i = 0; i < NROWS; i++)); do
    [ "${K[i]}" = twin ] && twin=1
    [ "${K[i]}" = runs-twin ] && runs=1
    [ "${K[i]}" = minus ] && { minus=1; [ "${V[i]}" != pause-cycles ] || less=${A[i]}; }
    [ "${K[i]}" = stop ] && [ "${V[i]}" = pause-cycles ] && more=${A[i]}
  done
  MINUS_UNIT=$minus
  # The two `pause-cycles` of a unit that differ in the cycle alone are cut from
  # one log (see `minus` above). ONE_LOG is the earlier cycle.
  ONE_LOG=""
  if [ -n "$more" ] && [ -n "$less" ] && [ "${more#* }" = "${less#* }" ]; then
    ONE_LOG=${less%% *}
    case "$ONE_LOG" in ''|*[!0-9]*) die2 "${U}: minus 의 주기가 정수가 아닙니다 — $less" ;; esac
    [ "$ONE_LOG" -lt "${more%% *}" ] 2>/dev/null || die2 "${U}: minus 의 주기가 stop 의 주기보다 앞이 아닙니다 — $less"
  fi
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

  S_LESS="" L_VALUES=""
  if [ "$each" = 1 ]; then
    [ -z "$ONE_LOG" ] || die2 "${U}: stop each 와 minus pause-cycles 는 함께 쓰지 못합니다"
    for label in $labels; do
      run_once "$label"
      [ -z "${ATTR_OUT:-}" ] || printf '%s %s\n' "$R_LOG" "$R_CUT" >> "$ATTR_OUT"
      printf '%s.%s=%s\n%s.%s.cycles-seconds=%s\n' "$p" "$label" "$R_COUNT" "$p" "$label" "$R_EL"
      S_COUNT=$((S_COUNT + R_COUNT)) S_FORK=$((S_FORK + R_FORK)) S_EXEC=$((S_EXEC + R_EXEC))
      S_SELF=$((S_SELF + R_SELF)) S_UN=$((S_UN + R_UN)) S_BY=$((S_BY + R_BY)) S_DIST=$((S_DIST + R_DIST))
    done
  else
    run_once "$labels"
    S_LESS=$L_VALUES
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
    if [ -n "$ONE_LOG" ]; then
      read -r S_COUNT S_FORK S_EXEC S_SELF S_UN S_BY S_DIST <<EOF
$S_LESS
EOF
    else
      a=${ATTR_OUT:-}
      ATTR_OUT="" MINUS=1
      measure_values "$p"
      ATTR_OUT=$a MINUS=0
    fi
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
  ( cd "$REPO" && find plugins/cc-cmds/orchestrator plugins/cc-cmds/hooks plugins/cc-cmds/hostq tests/fixtures/measure-spawn-count/runs \
      -type f -name '*.sh' ! -name 'test-*' ) | LC_ALL=C sort |
    while IFS= read -r f; do
      LC_ALL=C awk -f "$WORK/extract.awk" "$REPO/$f" | awk -F'\t' -v f="$f" '$1 == "D" { print $3 "\t" f }'
    done > "$WORK/attr.$u.defs"
  while read -r logs cut; do
    head -n "$cut" "$logs"
  done < "$ATTR_OUT" | awk -v u="$u" -v defs="$WORK/attr.$u.defs" '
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
attribute_to_file() { attribute "$1" > "$WORK/attribution.$1"; }
attribution_table() {
  local u tab keep
  tab=$(printf '\t')
  keep="$WORK/attribution.summary"
  if [ -f "$ATTRIBUTION" ]; then grep "^summary$tab" "$ATTRIBUTION" > "$keep"; else : > "$keep"; fi
  {
    printf 'kind\tunit\tfile\tfunction\tcount\n'
    set --
    for u in $UNITS; do case "$u" in U2|U4|U9|U10) ;; *) set -- "$@" "$u" ;; esac; done
    each_unit attribute_to_file "$@" || exit 2
    for u in "$@"; do
      awk -F'\t' '{ s[$3] += $5 } END { for (f in s) print "file\t" $2 "\t" f "\t-\t" s[f] }' "$WORK/attribution.$u" |
        LC_ALL=C sort -t "$tab" -k5,5nr -k3,3
      cat "$WORK/attribution.$u"
    done
    cat "$keep"
  } > "$WORK/attribution.new" || exit 2
  mv "$WORK/attribution.new" "$ATTRIBUTION"
}

# each_unit <command> <unit…> — runs `<command> <unit>` for every unit, JOBS at a
# time, and prints their outputs in the units' order. A unit has its own copy
# root, log and stubs, so units measured side by side count what they count
# alone. A unit that fails stops the units not yet started, and the status is 2.
each_unit() {
  local cmd=$1 j u d pids="" p
  shift
  d=$(mktemp -d "$WORK/units.XXXXXX") || die2 "mktemp 실패"
  for ((j = 0; j < JOBS; j++)); do
    ( for u in "$@"; do
        [ ! -e "$d/failed" ] || exit 0
        mkdir "$d/$u.taken" 2>/dev/null || continue
        ( "$cmd" "$u" ) > "$d/$u.out" || : > "$d/failed"
      done ) &
    pids="$pids $!"
  done
  for p in $pids; do wait "$p" || : > "$d/failed"; done
  for u in "$@"; do [ ! -f "$d/$u.out" ] || cat "$d/$u.out"; done
  [ ! -e "$d/failed" ] || exit 2
}

run_units() { each_unit measure_unit "$@"; }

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

# ---------------------------------------------------------------------------
# The increment of one idle session and one idle run, state by state.
# ---------------------------------------------------------------------------
INC_SESSION_CAP=1 INC_RUN_CAP=5
# The parts no unit measures, in processes: a turn of the watch, checks and
# feed scripts together, and the supervisor of a live stage in 1000 seconds.
INC_WATCHERS=36 INC_SUPERVISOR=180
# A session whose run waits for an account has its facts computed four times
# in ten minutes: the wait's row, the growth the watcher writes, the stall mark
# after it, and the timed one.
INC_ACCOUNT_FACTS=4 INC_ACCOUNT_SECONDS=600
# Seconds between two facts computations of a tree without the constant.
INC_FACTS_NOW=60

# source_number <var> <file> <sed script> [<value when absent>] — the one whole
# number above 0 the script prints from the file.
source_number() {
  local v
  [ -f "$INC_SOURCES/$2" ] || die2 "간격을 읽을 파일이 없습니다 — $2"
  v=$(sed -n "$3" "$INC_SOURCES/$2" | LC_ALL=C sort -u)
  [ -n "$v" ] || v=${4:-}
  case "$v" in ''|0*|*[!0-9]*) die2 "$2 에서 $1 간격을 읽지 못했습니다" ;; esac
  printf -v "$1" '%s' "$v"
}
# constant <var> <file> <name> [<value when absent>] — a `NAME=<n>` line.
constant() {
  source_number "$1" "$2" "s/^\\(readonly \\)\\{0,1\\}$3 *= *\\([0-9][0-9]*\\)\\(\\.0\\)\\{0,1\\}\\([^0-9.].*\\)\\{0,1\\}\$/\\2/p" "${4:-}"
}

# part <count> <seconds> — adds a part to SUM, rounded up.
part() { SUM=$((SUM + ($1 * 1000 + $2 - 1) / $2)); }

# state <name> <cap, or `-` for a state only printed> — SUM as the state's line.
state() {
  printf 'increment.%s=%d.%03d cap=%s' "$1" "$((SUM / 1000))" "$((SUM % 1000))" "$2"
  if [ "$2" = - ]; then printf ' (출력만)\n'; return 0; fi
  if [ "$SUM" -gt "$(($2 * 1000))" ]; then INC_OVER=1; printf ' 넘음\n'; else printf '\n'; fi
}

# relay <member> <fifo|no-fifo> [growing] — the relay's part on that member.
# Q, F and D are the counts of its quiet turn without and with the FIFO and of a
# turn that derives, which is measured with the FIFO. A wait for a merge turn
# pauses no longer with the FIFO than without it.
relay() {
  local q f d turn quiet derive
  case "$1" in
    stage)    q=$U22 f=$U47 d=$U55 ;;
    ci)       q=$U33 f=$U34 d=$U48 ;;
    stage-ci) q=$U35 f=$U36 d=$U49 ;;
    reset)    q=$U37 f=$U38 d=$U50 ;;
    account)  q=$U39 f=$U40 d=$U51 ;;
    base)     q=$U41 f=$U42 d=$U52 ;;
    recheck)  q=$U43 f=$U44 d=$U53 ;;
    confirm)  q=$U45 f=$U46 d=$U54 ;;
    merge)    q=$U63 f=$U64 d=$U65 ;;
    hold)     q=$U66 f=$U67 d=$U68 ;;
  esac
  if [ "$2" = fifo ]; then turn=$I_WAKE quiet=$f derive=$d
  else turn=$I_WAIT quiet=$q derive=$((d - f + q)); fi
  [ "$1" != merge ] || turn=$I_WAIT
  [ "$derive" -ge "$quiet" ] || derive=$quiet
  if [ "$I_DERIVE" = 0 ] || [ "${3:-}" = growing ]; then
    part "$derive" "$turn"
  else
    part "$quiet" "$turn"
    if [ "$1" = confirm ]; then part "$((3 * d))" "$I_CONFIRM"; else part "$d" "$I_DERIVE"; fi
  fi
  case "$1" in
    recheck) part "$((U56 > U43 ? U56 - U43 : 0))" "$I_SAMPLE" ;;
    confirm) part "$((U57 > U45 ? U57 - U45 : 0))" "$I_CONFIRM" ;;
    hold) part "$U69" "$I_COUNT" ;;
  esac
}

# run_parts <state> <fifo|no-fifo> <seat|fleet> [<count of the fleet's check>]
run_parts() {
  local check
  SUM=0
  part "$INC_WATCHERS" "$I_WATCH"
  case "$1" in
    approval) ;;
    queue|queue-two)
      relay stage "$2"; SUM=$((SUM + INC_SUPERVISOR))
      part "$U24" "$I_QUEUE"; part "$U25" "$I_MINUTE"; part "$U26" "$I_KEEPALIVE"
      # A second command waits behind the first one's ticket, on the slots.
      if [ "$1" = queue-two ]; then
        SUM=$((SUM + INC_SUPERVISOR))
        part "$U23" "$I_QUEUE"; part "$U25" "$I_MINUTE"; part "$U26" "$I_KEEPALIVE"
      fi ;;
    stage-growing) relay stage "$2" growing; SUM=$((SUM + INC_SUPERVISOR)) ;;
    stage|stage-ci) relay "$1" "$2"; SUM=$((SUM + INC_SUPERVISOR)) ;;
    *) relay "$1" "$2" ;;
  esac
  [ "$3" = fleet ] || return 0
  # A run that waits for its base branch waits because it is red.
  if [ "$1" = base ]; then check=$U31; else check=$U28; fi
  part "${4:-$check}" "$I_CHECK"
  part "$U27" "$I_TICK"
}

session_parts() { # session_parts <state>
  local facts=${I_FACTS:-$INC_FACTS_NOW} fast=$((U9 + 1 + U10 + 1))
  SUM=0
  case "$1" in
    none) part "$((U58 + 2))" "$I_DRAW" ;;
    live) part "$fast" "$I_DRAW"; part "$((U59 + 2))" "$facts" ;;
    live.observer-off) part "$((U5 + 1 + U6 + 1))" "$I_DRAW" ;;
    ended|idle)
      if [ "$1" = ended ]; then set -- "$U60"; else set -- "$U61"; fi
      if [ -z "$I_FACTS" ]; then part "$(($1 + 2))" "$I_DRAW"
      else part "$fast" "$I_DRAW"; part "$(($1 + 2))" "$facts"; fi ;;
    account)
      # Its computation is held at no less than a live run's, whose session
      # index lists more runs.
      set -- "$U62"; [ "$U59" -le "$1" ] || set -- "$U59"
      part "$fast" "$I_DRAW"
      if [ -z "$I_FACTS" ]; then part "$(($1 + 2))" "$facts"
      else part "$((INC_ACCOUNT_FACTS * ($1 + 2)))" "$INC_ACCOUNT_SECONDS"; fi ;;
  esac
}

increment() {
  local u v s w by over
  local I_DRAW I_WATCH I_CHECKS I_FEED I_WAIT I_WAKE I_CONFIRM I_SAMPLE I_CHECK I_TICK I_QUEUE I_MINUTE
  local I_KEEPALIVE I_COUNT I_DERIVE I_FACTS SUM INC_OVER=0
  local orch=plugins/cc-cmds/orchestrator hq=plugins/cc-cmds/hostq/hostq.sh
  [ -z "$INC_SOURCES" ] || printf 'increment-sources=%s\n' "$INC_SOURCES"
  INC_SOURCES=${INC_SOURCES:-$REPO}
  source_number I_DRAW $orch/statusline-command.sh 's/.*\.statusLine\.refreshInterval = \([0-9][0-9]*\).*/\1/p'
  source_number I_WATCH $orch/watch.sh 's/^RUN_DIR=.* INTERVAL=\([0-9][0-9]*\);.*/\1/p'
  source_number I_CHECKS $orch/checks.sh 's/^RUN_DIR=.* INTERVAL=\([0-9][0-9]*\);.*/\1/p'
  source_number I_FEED $orch/feed.sh 's/^RUN_DIR=.* INTERVAL=\([0-9][0-9]*\);.*/\1/p'
  # The three share one count, so the shortest interval stands for all.
  [ "$I_CHECKS" -ge "$I_WATCH" ] || I_WATCH=$I_CHECKS
  [ "$I_FEED" -ge "$I_WATCH" ] || I_WATCH=$I_FEED
  constant I_WAIT $orch/gate.sh GATE_WAIT_POLL_SECONDS
  constant I_WAKE $orch/gate.sh GATE_WAKE_MAX_SECONDS
  constant I_CONFIRM $orch/gate.sh GATE_CONFIRM_POLL_SECONDS
  constant I_SAMPLE $orch/gate.sh GATE_LOAD_WAIT_SAMPLE_SECONDS
  constant I_COUNT $orch/ci-budget.sh CC_CI_BUDGET_CACHE_SECONDS
  constant I_CHECK $orch/fleet.sh FLEET_MASTER_INTERVAL_SECONDS
  source_number I_QUEUE $hq '/^hq_poll()/,/^}/s/.*) v=\([0-9][0-9]*\) ;;.*/\1/p'
  source_number I_MINUTE $hq '/^hq_wait()/,/^}/s/.*now - last)) -ge \([0-9][0-9]*\) .*/\1/p'
  source_number I_KEEPALIVE plugins/cc-cmds/hooks/stage-cache-keepalive.sh \
    's/^poll=$(positive_or "${CC_CMDS_CACHE_KEEPALIVE_POLL_SECS:-}" \([0-9][0-9]*\))$/\1/p'
  constant I_TICK $orch/fleet.sh FLEET_MASTER_WATCH_TICK_SECONDS 1
  # 999999 stands for the two whose absence changes the sum and not only a number.
  constant I_DERIVE $orch/gate.sh GATE_RELAY_DERIVE_MAX_SECONDS 999999
  [ "$I_DERIVE" != 999999 ] || I_DERIVE=0
  constant I_FACTS $orch/observer.py FACTS_RECOMPUTE_MAX_S 999999
  [ "$I_FACTS" != 999999 ] || I_FACTS=""

  set -- U5 U6 U9 U10 U22
  # U29 and U30 are one more check with another number of runs and check runs:
  # their bounds hold them, and no state adds them.
  for u in $UNITS; do case "$u" in U29|U30) ;; U2[3-9]|U[3-6][0-9]) set -- "$@" "$u" ;; esac; done
  if [ -n "$INC_COUNTS" ]; then
    printf 'increment-counts=%s (재지 않고 받은 셈)\n' "$INC_COUNTS"
  else
    INC_COUNTS="$WORK/increment.counts"
    SMALL_ONLY=1 NO_RUNS_TWIN=1
    run_units "$@" > "$WORK/increment.units" || exit 2
    for u in "$@"; do printf '%s %s\n' "$u" "$(sed -n "s/^$u=//p" "$WORK/increment.units")"; done > "$INC_COUNTS"
  fi
  for u in "$@"; do
    v=$(awk -v u="$u" '$1 == u { print $2; exit }' "$INC_COUNTS")
    case "$v" in ''|*[!0-9]*) die2 "$u 의 셈이 없습니다" ;; esac
    local "$u=$v"
    printf '%s=%s\n' "$u" "$v"
  done

  for s in none live ended idle account; do
    session_parts "$s"; state "session.$s" "$INC_SESSION_CAP"
  done
  session_parts live.observer-off; state session.live.observer-off -
  for s in approval stage ci reset account base recheck confirm merge hold queue; do
    for w in no-fifo fifo; do
      for by in seat fleet; do
        run_parts "$s" "$w" "$by"; state "run.$s.$w.$by" "$INC_RUN_CAP"
      done
      [ "$s" = base ] || { run_parts "$s" "$w" fleet "$U31"; state "run.$s.$w.fleet.red-base" -; }
    done
  done
  for s in stage-ci stage-growing queue-two; do
    for w in no-fifo fifo; do
      run_parts "$s" "$w" seat; state "run.$s.$w.seat" -
    done
  done
  run_parts approval no-fifo fleet "$U32"; state run.approval.no-fifo.fleet.two-pairs -
  # The fleet's run nearest its cap, once the observer daemon checks the base
  # branch in the fleet's place: the seat's sum.
  run_parts queue no-fifo seat; state run.queue.no-fifo.fleet.daemon -
  return "$INC_OVER"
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
  cond|unit|attribute|attribution|all|baseline|reproduce|increment)
    IGN=$(ignored_fixtures) || die2 "무시된 픽스처를 git 으로 확인하지 못했습니다"
    [ -z "$IGN" ] || die2 "git 이 무시하는 픽스처가 있어 커밋된 트리에서 재현되지 않습니다 — $(printf '%s' "$IGN" | tr '\n' ' ')" ;;
esac

FP0=$(fixture_bytes all | sha256)
check_fixture() {
  [ "$(fixture_bytes all | sha256)" = "$FP0" ] || die2 "측정 뒤 커밋된 픽스처가 바뀌었습니다"
}

case "$MODE" in
  unit|attribute|attribution|calibrate|all|baseline|reproduce|increment) warn_script_stubs ;;
esac

case "$MODE" in
  static) static_report ;;
  names) all_names ;;
  extract) extract "$ONE" ;;
  pipeline) pipeline_count "$ONE" ;;
  loops) wait_loops "${LOOP_FILES[@]}" ;;
  calibrate) calibrate ;;
  cond) cond_rows ;;
  unit) run_units "$ONE" || exit 2; check_fixture ;;
  attribute) attribute "$ONE" || exit 2; check_fixture ;;
  attribution) attribution_table || exit 2; check_fixture ;;
  all) static_report; calibrate; run_units $UNITS || exit 2; check_fixture ;;
  baseline) baseline_table || exit 2; check_fixture ;;
  increment) increment; INC_RC=$?; check_fixture; exit "$INC_RC" ;;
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
