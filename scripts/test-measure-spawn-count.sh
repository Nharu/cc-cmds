#!/usr/bin/env bash
# Test scripts/measure-spawn-count.sh against its committed baseline and bounds.
#
# The tool is a claim — "this is how many processes a unit of resident work
# costs" — and the slices that follow it land on what it reports, so a broken
# count is worse than none: a slice that changed nothing would read as cheaper.
#
# TWO KINDS OF ASSERTION, because only one of them is host independent, and
# they run under two invocations.
#
#   - With no argument, the STATIC count. It reads source, not a run, so it
#     holds on every host: for each of the ten target scripts, the exec sites
#     by absolute path and the pipeline elements whose first word is a builtin
#     (neither of which the run count sees) are no more than the baseline's,
#     and every name a target runs through PATH is on the stub list. A name off
#     the list would be a process the run count cannot see. Two more static
#     facts are held here: the unit list is the same in the tool, in this
#     suite and in the gate suite's section that runs it, and every waiting
#     loop of the resident scripts (below) is listed in `wait-loops.tsv` with
#     the unit that measures it or the reason none does. Both invocations hold
#     that the baseline was written with bash 3.2, the bash the sessions run: one
#     written with another bash would read as another host here, and skip every
#     run assertion.
#   - With `--runs`, first THE INCREMENT, the sums of `--increment`, on every
#     Darwin host. They are judged on numbers fixed in `increment/` and not on
#     a measurement, so a host whose conditions differ from the baseline's
#     still judges them: `counts` holds a count for each unit, `sources` one
#     interval for each constant, `want` the sums worked out apart from the
#     tool, and `sources-now` the files that lack the three constants the tool
#     has a value for without them, with their sums in `want-now`. Each judged
#     state has its own `증가분 <state>` line. The caps are held at their edge:
#     a sum equal to its cap passes and one 1/1000 above it does not. Then the
#     same states are judged on this tree, its units measured and its intervals
#     read: `--increment` must end 0, and each state has its own
#     `이 트리의 증가분 <state>` line. A run that `--units` narrows leaves the
#     tree's sums out, and says so in one line. Anywhere but on Darwin one line
#     says the sums are skipped.
#   - Then, still with `--runs`, the RUN count. It depends on the host, so it is asserted
#     only when the measuring conditions the baseline records equal the present
#     ones. A different `uname -s` or bash version is another host, and so is a
#     different list of stub names whose real binary is a bash script (the
#     `script-stubs` condition, which the tool's `BASH_ENV` would trace into a
#     count): one line says so, with the names, and the suite passes with
#     nothing measured. A different digest of
#     the stub list, the unit specs or the fixtures, or a different U8 caller,
#     on the same host, is a baseline that was not regenerated with the change
#     that moved it, and fails. Then: the calibration target counts 6, the
#     builtin pipeline line counts 1 and the function pipeline line counts 2
#     (the omission the tool's head comment states, measured as it states it),
#     the four `pause-*` controls count 2, 0, 6 and 4 (a loop that pauses with
#     `sleep` and one that pauses with `read -t` are cut at the same turn), every
#     unit counts no more than its bound, no command the trap saw run by
#     name went around its stub, a unit with a twin counts the same on its
#     small ledgers and on the grown ones, and a unit counts the same with
#     three more live runs beside its own, copied from its run and listed where
#     it looks for runs (the run-count twin). A positive control that reads one
#     file per listed run counts three more, so the twin can fail.
#
# A BOUND is `tests/fixtures/measure-spawn-count/bounds/<unit>`: one line, the
# unit's largest allowed count, followed by ` no-twin` for a unit measured on
# its small ledgers only and then by ` no-runs-twin` for a unit whose count is
# not held against the number of live runs. U18's bound is not of U18's count
# but of U18 less U16, the cost of one turn of the supervisor's wait loop, and
# its run-count twin compares that difference too. U20, U21 and U22 are one turn
# of a loop already: the tool prints their second cycle less their first. The
# slices that make a unit cheaper lower its bound with the change.
#
# UNITS WITHOUT A TWIN ARE MEASURED SIDE BY SIDE by `--runs` alone: those from
# U23 on whose bound carries `no-runs-twin` and whose spec has no `twin` row, three
# at a time or one for each CPU when there are fewer, before the rest. Each has
# a copy root, a log and stubs of its own, so it counts what it counts alone.
# Verdicts are still made one unit after another. `--round` and `--units`
# measure one unit at a time, so that a run cut off part way has kept
# everything before the unit it was at.
#
# A WAITING LOOP is one of a file under `plugins/cc-cmds/orchestrator/` or
# `plugins/cc-cmds/hostq/`, or of the cache keepalive hook, found in either of
# two ways:
#
#   - the tool's `--loops`: a `while` or `until` of any form that pauses with
#     `sleep` or a `read` given `-t`, itself or through a function it calls;
#   - a `while :; do` or `while true; do`, from its head line to the `done` at
#     the same indentation, whose lines other than comments hold `sleep`, a
#     `read` with `-t`, `$(date`, `date -u`, `date +`, `SECONDS`, a `*_is_live`
#     call or `kill -0`. It finds a loop whose pause is more than one call away.
#
# Each is a `<file> <function>` pair (`(main)` at a script's top level), and
# `wait-loops.tsv` lists exactly those pairs, each with the unit list
# (comma-separated) that measures it or `제외` and the reason.
#
# A TARGET THAT REWRITES PATH is the case the stub-bypass assertion is for: a
# rewrite that puts the system directories first would hide every command after
# it from the stubs. Each target the static count reports with a `pathrewrite`
# line must be run by a unit named in `REWRITE_UNITS` below, and that unit must
# show stub lines and no bypass — so a rewrite is measured, not assumed away. A
# rewriting target no unit runs fails the suite.
#
# WHAT IS DELIBERATELY NOT ASSERTED: that the counts equal the baseline. That is
# `measure-spawn-count.sh --reproduce`, which is not part of this suite — a slice
# that makes a unit cheaper must not fail here for having done so.
#
# A ROUND SURVIVES THE PROCESS. `--runs` alone keeps its results in a scratch
# directory that goes with it, so a run cut off part way leaves nothing. With
# `--round <name>` each unit's raw output is kept under the git common directory
# (`cc-cmds-measure-spawn/<name>/<input digest>/<unit>`) as soon as it is
# measured, and a later run of the same round measures only what is missing. A
# kept output is used only when the measured input is the same: the working-tree
# bytes of the plugin, of the tool and of `runs/`, the seven conditions, the
# kernel, HOME, and the binary each stub name resolves to, all in the digest,
# and the arguments the unit was measured with, in the record. The verdict is
# never kept. It is made again each time from the raw output and the present
# bounds, so a count over its bound stays a failure in its round, and a lowered
# bound is judged without measuring again.
#
#   - THE VERDICT ON EVERY UNIT is `--runs --round <name>` exiting 0 with a
#     scope line that reads `판정 69/69`. Exit 0 alone says only that what this
#     run selected passed; a host whose conditions differ also exits 0, with
#     `판정 0/69`.
#   - AN INDEPENDENT MEASUREMENT NEEDS A NEW ROUND NAME. The same name on the
#     same tree reads back what it kept and measures nothing.
#   - A round no run has used for 14 days is removed by the next `--round` run.
#
# Usage:
#   bash scripts/test-measure-spawn-count.sh          the static count
#   bash scripts/test-measure-spawn-count.sh --runs   the run count
#   bash scripts/test-measure-spawn-count.sh --runs --units U1,U2
#                                                     the run count of these
#                                                     units; U18 brings U16,
#                                                     whose count it is held
#                                                     against
#   bash scripts/test-measure-spawn-count.sh --runs --round <name>
#                                                     measure what the round
#                                                     still lacks and judge
#                                                     every unit
#   bash scripts/test-measure-spawn-count.sh --runs --round <name> --units U1,U2
#                                                     the same, these units only
#
# <name> is 1 to 64 of `a-z0-9._-`, starting with a letter or a digit. Exit 2 is
# a usage error, or `--round` outside a git repository.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
MEASURE="$script_dir/measure-spawn-count.sh"
FIX="$repo_root/tests/fixtures/measure-spawn-count"
BASELINE="$FIX/baseline.tsv"
BOUNDS_DIR="$FIX/bounds"
UNITS="U1 U2 U3 U4 U5 U6 U7 U8 U9 U10 U11 U12 U13 U14 U15 U16 U17 U18 U19 U20 U21 U22 U23 U24 U25 U26 U27 U28 U29 U30 U31 U32 U33 U34 U35 U36 U37 U38 U39 U40 U41 U42 U43 U44 U45 U46 U47 U48 U49 U50 U51 U52 U53 U54 U55 U56 U57 U58 U59 U60 U61 U62 U63 U64 U65 U66 U67 U68 U69"
WAIT_LOOPS="$FIX/wait-loops.tsv"
GATE_SUITE="$script_dir/test-gate.sh"
# The unit that runs each target which rewrites PATH: `<target> <unit>` lines.
# The status line and the pane write PATH only as a prefix of the one command
# that starts the observer when python3 is off PATH and `/usr/bin/python3` is
# there, so no later command is hidden; their units still show that every other
# command goes through the stubs. The focus helper puts the system directories
# last, after the stubs.
REWRITE_UNITS="plugins/cc-cmds/orchestrator/gate.sh U8
plugins/cc-cmds/hooks/gate-pretool.sh U7
plugins/cc-cmds/orchestrator/statusline.sh U5
plugins/cc-cmds/orchestrator/run-pane.sh U6
plugins/cc-cmds/orchestrator/notify-focus.sh U15"

usage() {
  [ -z "${1:-}" ] || printf 'test-measure-spawn-count: %s\n' "$1" >&2
  printf 'usage: test-measure-spawn-count.sh [--runs [--units <U1,U2,...>] [--round <name>]]\n' >&2
  exit 2
}

# The characters are written out: a range such as `[a-z]` takes capitals too in
# some locales, and `R1` and `r1` are one directory on a case-insensitive disk.
valid_round() {
  case "$1" in
    ''|[._-]*|*[!abcdefghijklmnopqrstuvwxyz0123456789._-]*) return 1 ;;
  esac
  [ "${#1}" -le 64 ]
}

# SELECTED is the units this run measures, in the order of UNITS. SCOPED is set
# when either option was given, the runs that print the scope line.
MODE=static SELECTED=$UNITS SCOPED="" ROUND="" STORE=""
case "${1:-}" in
  '') ;;
  --runs)
    MODE=runs; shift
    picked=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --units)
          [ -z "$picked" ] || usage "--units 를 두 번 주었습니다"
          [ "$#" -ge 2 ] || usage "--units 에 단위가 없습니다"
          rest=$2,
          while [ -n "$rest" ]; do
            u=${rest%%,*}; rest=${rest#*,}
            case "$u" in ''|*[!U0123456789]*) usage "--units 의 '$2' 는 쉼표로 이은 단위 목록이 아닙니다" ;; esac
            case " $UNITS " in *" $u "*) ;; *) usage "알 수 없는 단위: $u" ;; esac
            picked="$picked $u"
          done
          shift 2 ;;
        --round)
          [ -z "$ROUND" ] || usage "--round 를 두 번 주었습니다"
          [ "$#" -ge 2 ] || usage "--round 에 회차 이름이 없습니다"
          valid_round "$2" || usage "회차 이름 '$2' 는 a-z0-9 로 시작하는 a-z0-9._- 1~64자가 아닙니다"
          ROUND=$2
          shift 2 ;;
        *) usage "알 수 없는 인자: $1" ;;
      esac
    done
    [ -z "$picked$ROUND" ] || SCOPED=1
    if [ -n "$ROUND" ]; then
      STORE=$(cd "$repo_root" && git rev-parse --git-common-dir 2>/dev/null) || STORE=""
      [ -n "$STORE" ] || usage "--round 는 git 레포 안에서만 씁니다: $repo_root"
      case "$STORE" in /*) ;; *) STORE="$repo_root/$STORE" ;; esac
      STORE="$STORE/cc-cmds-measure-spawn"
    fi
    if [ -n "$picked" ]; then
      case "$picked " in
        *" U16 "*) ;;
        *" U18 "*)
          picked="$picked U16"
          printf 'U18 의 판정이 U16 의 셈을 읽으므로 U16 을 함께 고릅니다\n' ;;
      esac
      SELECTED=""
      for u in $UNITS; do
        case "$picked " in *" $u "*) SELECTED="${SELECTED:+$SELECTED }$u" ;; esac
      done
    fi ;;
  *) usage ;;
esac
# THE RUN COUNT MEASURES WITH THE SYSTEM BASH. The baseline's `bash` condition
# is the version of the first `bash` on PATH, so a caller whose PATH starts
# with another bash (a newer one from a package manager, a test's stand-in)
# would read as another host and skip every run assertion.
if [ "$MODE" = runs ]; then
  PATH="/bin:$PATH"; export PATH
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-measure-spawn-test.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# field <file> <key> — the value of the first `<key>=` line. The key is compared
# as a string, not a pattern: keys carry repo paths with `/` and `.`.
field() { awk -v k="$2=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' "$1"; }
is_int() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

# The units this run measured and the ones it read back, comma-joined, the
# positive control left out.
MEASURED="" REUSED=""

# scope_line — how much of the unit list this run judged. A unit whose
# measurement failed is neither measured nor read back, so it is left over.
scope_line() {
  local u n=0 total=0 left=""
  for u in $UNITS; do
    total=$((total + 1))
    case ",$MEASURED,$REUSED," in
      *",$u,"*) n=$((n + 1)) ;;
      *) left="${left:+$left,}$u" ;;
    esac
  done
  printf '범위: 판정 %d/%d · 새로 잰 단위 %s · 다시 쓴 단위 %s · 남은 단위 %s\n' \
    "$n" "$total" "${MEASURED:-없음}" "${REUSED:-없음}" "${left:-없음}"
}

finish() {
  [ -z "$SCOPED" ] || scope_line
  printf 'test-measure-spawn-count: %d passed, %d failed\n' "$passed" "$failed"
  [ "$failed" = 0 ] || exit 1
  exit 0
}

[ -f "$MEASURE" ] || { printf 'FAIL: measure-spawn-count.sh not found\n' >&2; exit 2; }
# A missing baseline is a harness defect, not a pass with nothing to compare.
[ -f "$BASELINE" ] || { printf 'FAIL: baseline not found: %s\n' "$BASELINE" >&2; exit 2; }

# ---------------------------------------------------------------------------
# The kept results of a round.
# ---------------------------------------------------------------------------

# input_digest — one sha256 over everything that can move a count, on stdout. It
# fails, with the reason on stderr, rather than print a digest of less: a git,
# shasum or `--cond` that failed would otherwise give two trees one value.
#
# Ignored files are left out, because running the targets makes some
# (`__pycache__`). What a path is made of goes in two lists in one order, the
# paths with their executable bit and then the hashes of those that exist, so
# shasum is started once per list and not once per file. The stub names are
# resolved by the rule of the tool's `stub_real`: on PATH less its `.shim` and
# `shims` directories, else on PATH less its `.shim` directories only.
input_digest() {
  local d="$WORK/digest" f x p n real
  rm -rf "$d" && mkdir -p "$d" || return 1
  bash "$MEASURE" --cond > "$d/cond" || { printf '측정 조건을 읽지 못했다\n' >&2; return 1; }
  ( cd "$repo_root" && git ls-files -z -c -o --exclude-standard -- \
      plugins/cc-cmds scripts/measure-spawn-count.sh tests/fixtures/measure-spawn-count/runs ) > "$d/ls" &&
    LC_ALL=C sort -z -u < "$d/ls" > "$d/paths" && [ -s "$d/paths" ] ||
    { printf '측정 입력의 파일 목록을 읽지 못했다\n' >&2; return 1; }
  : > "$d/files"
  while IFS= read -r -d '' f; do
    p="$repo_root/$f"
    if [ -L "$p" ] || { [ -e "$p" ] && [ ! -f "$p" ]; }; then
      printf '측정 입력에 일반 파일이 아닌 경로가 있다: %s\n' "$f" >&2
      return 1
    fi
    if [ -f "$p" ]; then
      x=-; [ ! -x "$p" ] || x=x
      printf '%s\0' "$p" >> "$d/files"
    else
      x=없음
    fi
    printf '%s %s\0' "$x" "$f"
  done < "$d/paths" > "$d/modes" || return 1
  : > "$d/bins"
  (
    p="" q="" IFS=:
    for n in $PATH; do
      case "$n" in *.shim|*.shim/) continue ;; esac
      p="${p:+$p:}$n"
      case "$n" in */shims|*/shims/|shims|shims/) continue ;; esac
      q="${q:+$q:}$n"
    done
    while IFS= read -r n; do
      [ -n "$n" ] || continue
      if real=$(PATH=$q type -P "$n") || real=$(PATH=$p type -P "$n"); then
        printf '%s\0' "$real" >> "$d/bins"
      else
        real=없음
      fi
      printf 'stub %s %s\n' "$n" "$real"
    done < "$FIX/runs/spec/stubs" > "$d/stubs"
  ) && [ -s "$d/files" ] && [ -s "$d/bins" ] ||
    { printf '측정 입력의 파일이나 스텁 이름의 실제 바이너리를 찾지 못했다\n' >&2; return 1; }
  # The repository's place is not an input: two worktrees of one tree share a
  # round, so the hashes go in without the paths they were read from.
  xargs -0 shasum -a 256 < "$d/files" > "$d/files.sum" &&
    xargs -0 shasum -a 256 < "$d/bins" > "$d/bins.sum" &&
    sed 's/^\\//; s/ .*$//' "$d/files.sum" > "$d/files.hash" ||
    { printf '측정 입력의 해시를 구하지 못했다\n' >&2; return 1; }
  {
    cat "$d/cond" && uname -srm && printf 'HOME %s\n' "${HOME:-}" &&
      cat "$d/stubs" "$d/bins.sum" "$d/modes" "$d/files.hash"
  } > "$d/all" && shasum -a 256 < "$d/all" > "$d/sum" || return 1
  read -r x p < "$d/sum" && [ "${#x}" = 64 ] && printf '%s\n' "$x"
}

# record_load <unit> <arguments> — put a kept output of this round and input
# where a measurement would write it, and set `kept_at`. A record any line of
# which is not what this run would have written is no record.
record_load() {
  local f="$STORE/$ROUND/$INPUT/$1" part="$WORK/$1.part" v r u i a t h
  [ -f "$f" ] || return 1
  {
    IFS= read -r v && IFS= read -r r && IFS= read -r u && IFS= read -r i &&
      IFS= read -r a && IFS= read -r t && IFS= read -r h && cat > "$part"
  } < "$f" || return 1
  [ "$v" = "형식: 1" ] && [ "$r" = "회차: $ROUND" ] && [ "$u" = "단위: $1" ] &&
    [ "$i" = "입력: $INPUT" ] && [ "$a" = "인자: $2" ] && [ "$h" = "출력:" ] || return 1
  [ "$(tail -n 1 "$part")" = "끝" ] || return 1
  sed '$d' "$part" > "$WORK/$1.out" || return 1
  is_int "$(field "$WORK/$1.out" "$1")" || return 1
  kept_at=${t#"잰 시각: "}
}

# record_save <unit> <arguments> — keep the output just measured. The rename
# leaves either the whole record or none, so two runs of one round need no lock
# and a killed one leaves nothing that would have to be cleared.
record_save() {
  local d="$STORE/$ROUND/$INPUT" tmp
  mkdir -p "$d" || return 1
  tmp=$(mktemp "$d/.r.XXXXXX") || return 1
  if { printf '형식: 1\n회차: %s\n단위: %s\n입력: %s\n인자: %s\n잰 시각: %s\n출력:\n' \
         "$ROUND" "$1" "$INPUT" "$2" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" &&
       cat "$WORK/$1.out" && printf '끝\n'; } > "$tmp" && mv -f "$tmp" "$d/$1"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# measure_unit <unit> [<argument>...] — the unit's output in `$WORK/<unit>.out`,
# read back from the round or measured, with the tool's exit code. A kept output
# lands where a measured one would, so no assertion below tells them apart. An
# input that moved while the unit ran ends the suite: the values already read
# belong to another tree than the ones still to come.
measure_unit() {
  local u=$1 rc now kept_at=""
  shift
  if [ -n "$ROUND" ] && record_load "$u" "$*"; then
    printf '다시 쓴 결과: %s (잰 시각 %s)\n' "$u" "$kept_at"
    [ "$u" = runs-control ] || REUSED="${REUSED:+$REUSED,}$u"
    return 0
  fi
  if [ -f "$WORK/$u.rc" ]; then
    read -r rc < "$WORK/$u.rc"
  else
    bash "$MEASURE" --unit "$u" "$@" > "$WORK/$u.out" 2>"$WORK/$u.err"
    rc=$?
  fi
  if [ "$rc" != 0 ] || ! is_int "$(field "$WORK/$u.out" "$u")"; then return "$rc"; fi
  if [ -n "$ROUND" ]; then
    now=$(input_digest 2>"$WORK/digest.err") || now=""
    if [ "$now" != "$INPUT" ]; then
      bad "$u 를 재는 동안 측정 입력이 그대로다" "시작 때 '$INPUT', 지금 '${now}' — 이 단위를 보존하지 않고 멈춘다 $(tr '\n' ' ' < "$WORK/digest.err")"
      finish
    fi
    record_save "$u" "$*" 2>"$WORK/record.err" ||
      bad "$u 결과 보존" "$STORE/$ROUND/$INPUT/$u 에 쓰지 못했다 — $(tr '\n' ' ' < "$WORK/record.err")"
  fi
  [ "$u" = runs-control ] || MEASURED="${MEASURED:+$MEASURED,}$u"
  return 0
}

# measure_ahead <unit>... — measure units that have no twin side by side, each
# exit code left in `$WORK/<unit>.rc` for `measure_unit`. A worker stops when the
# scratch directory is gone, which is what a cut-off suite leaves it.
measure_ahead() {
  local j n u pids="" p
  n=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || n=1
  is_int "$n" && [ "$n" -ge 1 ] || n=1
  [ "$n" -le 3 ] || n=3
  mkdir -p "$WORK/ahead"
  for ((j = 0; j < n; j++)); do
    ( for u in "$@"; do
        [ -d "$WORK/ahead" ] || exit 0
        mkdir "$WORK/ahead/$u" 2>/dev/null || continue
        bash "$MEASURE" --unit "$u" --small-only --no-runs-twin > "$WORK/$u.out" 2>"$WORK/$u.err"
        printf '%s\n' "$?" > "$WORK/$u.rc"
      done ) &
    pids="$pids $!"
  done
  for p in $pids; do wait "$p"; done
}

if [ -n "$ROUND" ]; then
  printf '보존 자리: %s\n' "$STORE/$ROUND"
  # The round's own time is renewed before the old ones go, so a round in use is
  # never the one removed.
  if ! { mkdir -p "$STORE/$ROUND" && touch "$STORE/$ROUND"; } 2>"$WORK/store.err"; then
    bad "회차의 보존 자리" "$STORE/$ROUND 를 만들지 못했다 — $(tr '\n' ' ' < "$WORK/store.err")"
    finish
  fi
  for d in "$STORE"/*; do
    valid_round "${d##*/}" && [ "${d##*/}" != "$ROUND" ] && [ -d "$d" ] && [ ! -L "$d" ] || continue
    [ -z "$(find "$d" -prune -mmin +20160)" ] || rm -rf "$d"
  done
fi

bash "$MEASURE" --static > "$WORK/static.txt" 2>"$WORK/static.err"
check "정적 셈이 성공한다" "$?" "0"

REGENERATE='PATH="/bin:$PATH" /bin/bash scripts/measure-spawn-count.sh --baseline'
cond_value() { awk -F '\t' -v n="$2" '$1 == "cond" && $2 == n { print $3; exit }' "$1"; }
base_bash=$(cond_value "$BASELINE" bash)
case "$base_bash" in
  3.2|3.2.*) ok "기준선이 bash 3.2 로 만들어졌다 ($base_bash)" ;;
  *) bad "기준선이 bash 3.2 로 만들어졌다" "cond bash 가 '$base_bash' 다 — 다시 만든다: $REGENERATE" ;;
esac

if [ "$MODE" = static ]; then
# ---------------------------------------------------------------------------
# The static count, on every host.
# ---------------------------------------------------------------------------
rows=$(awk -F '\t' '$1 == "abspath"' "$BASELINE" | wc -l | tr -d ' ')
check "기준선에 절대 경로 실행 행이 열 있다" "$rows" "10"
# The pipeline count on a known input, so a tokenizer that records nothing
# cannot pass the at-most-baseline assertions below. Counted: the builtin
# element of the first line, the one in a one-line function body, and the one
# inside a compound command that follows a `|`. Not counted: a function
# element, a function body's lone builtin, and a builtin standing alone.
cat > "$WORK/pipeline-known.sh" <<'EOF'
printf 'x\n' | tr x y >/dev/null
f() { printf 'y\n'; }
f | tr y z >/dev/null
g() { printf '%s' "$1" | cut -f1; }
x | { printf a | tr a b; }
echo alone
EOF
check "알려진 입력의 빌트인 파이프라인 요소 자리 수가 3 이다" \
  "$(bash "$MEASURE" --pipeline "$WORK/pipeline-known.sh" 2>&1)" "3"
rows=$(awk -F '\t' '$1 == "pipeline"' "$BASELINE" | wc -l | tr -d ' ')
check "기준선에 빌트인 파이프라인 요소 행이 열 있다" "$rows" "10"
while IFS="$(printf '\t')" read -r kind key want; do
  [ "$kind" = pipeline ] || continue
  got=$(field "$WORK/static.txt" "pipeline.$key")
  if is_int "$got" && is_int "$want" && [ "$got" -le "$want" ]; then
    ok "빌트인 파이프라인 요소 자리 수가 기준선 이하다 ($key: $got ≤ $want)"
  else
    bad "빌트인 파이프라인 요소 자리 수 ($key)" "지금 '$got', 기준선 '$want' — 이 자리의 포크는 실행 셈에 들지 않아, 늘면 실행 셈이 그만큼 덜 센다"
  fi
done < "$BASELINE"
while IFS="$(printf '\t')" read -r kind key want; do
  [ "$kind" = abspath ] || continue
  got=$(field "$WORK/static.txt" "abspath.$key")
  if is_int "$got" && is_int "$want" && [ "$got" -le "$want" ]; then
    ok "절대 경로 실행 자리 수가 기준선 이하다 ($key: $got ≤ $want)"
  else
    bad "절대 경로 실행 자리 수 ($key)" "지금 '$got', 기준선 '$want' — 스텁이 보지 못하는 실행이 늘면 실행 셈이 그만큼 덜 센다"
  fi
  got=$(field "$WORK/static.txt" "outside.$key")
  if [ "$got" = 0 ]; then
    ok "PATH 로 부르는 이름이 모두 스텁 목록에 있다 ($key)"
  else
    bad "스텁 목록 밖 이름 ($key)" "${got:-없음}개 — $(field "$WORK/static.txt" "outside-names.$key"). 목록 밖 이름의 프로세스는 셈에 잡히지 않는다"
  fi
done < "$BASELINE"
# Every unit has a bound, and every bound is one whole number with at most the
# `no-twin` and then the `no-runs-twin` mark after it.
for u in $UNITS; do
  bf="$BOUNDS_DIR/$u"
  if [ -f "$bf" ] && awk 'NR == 1 && $0 ~ /^[0-9]+( no-twin)?( no-runs-twin)?$/ { ok = 1 } END { exit !(ok && NR == 1) }' "$bf"; then
    ok "$u 의 상한 파일이 정수 하나다"
  else
    bad "$u 의 상한 파일" "$bf 가 없거나 '<정수>[ no-twin][ no-runs-twin]' 한 줄이 아니다"
  fi
done
# The unit list is one list: the tool measures these units, this suite asserts
# them and the gate suite's section runs this suite for them. A unit added to
# one place and not the others would be measured without a bound, or bound
# without being run.
tool_units=$(sed -n 's/^UNITS="\(.*\)"$/\1/p' "$MEASURE")
gate_units=$(awk '/^  for s118m_u in / { sub(/^  for s118m_u in /, ""); sub(/; do.*$/, ""); print; exit }' "$GATE_SUITE")
check "측정 도구의 단위 목록이 이 시험의 목록과 같다" "$tool_units" "$UNITS"
check "게이트 시험 118m 의 단위 목록이 이 시험의 목록과 같다" "$gate_units" "$UNITS"
# Every waiting loop of the resident scripts is listed with the unit that
# measures it, or excluded with a reason: a new loop that polls is a cost no
# bound holds until it is listed.
#
# loop_pairs <file>... — the waiting loops of the files as sorted `<file>
# <function>` lines, a relative path read from the repository root. It fails
# when the tool could not read a file through, rather than list fewer loops.
loop_pairs() {
  bash "$MEASURE" --loops "$@" > "$WORK/loops.tool" 2>"$WORK/loops.err" || return 1
  ( cd "$repo_root" && for f in "$@"; do
    awk -v f="$f" '
      function body_hit(s) {
        return (s ~ /(^|[^A-Za-z0-9_])sleep([^A-Za-z0-9_]|$)/ || s ~ /(^|[^A-Za-z0-9_])read [^;|&]*-t/ ||
                index(s, "$(date") || index(s, "date -u") || index(s, "date +") || index(s, "SECONDS") ||
                s ~ /_is_live/ || index(s, "kill -0"))
      }
      depth == 0 && /^[A-Za-z_][A-Za-z0-9_]*\(\) *\{/ { fn = $0; sub(/\(\).*$/, "", fn) }
      depth == 0 && /^\}/ { fn = "" }
      depth == 0 && /^[ \t]*while (:|true); do[ \t]*$/ {
        ind = $0; sub(/while.*$/, "", ind); depth = 1; hit = 0; next
      }
      depth == 1 {
        if ($0 == ind "done" || index($0, ind "done ") == 1 || index($0, ind "done<") == 1 || index($0, ind "done;") == 1) {
          if (hit) print f "\t" (fn == "" ? "(main)" : fn)
          depth = 0; next
        }
        line = $0; sub(/^[ \t]+/, "", line)
        if (substr(line, 1, 1) != "#" && body_hit(line)) hit = 1
      }' "$f"
  done ) > "$WORK/loops.lines" && LC_ALL=C sort -u "$WORK/loops.tool" "$WORK/loops.lines"
}
# loops_differ <found> <listed> — the pairs only one of the two holds, `<` in
# the list alone and `>` in the files alone; nothing when they are the same.
loops_differ() { diff "$2" "$1" | grep '^[<>]' | tr '\t\n' ' '; }

# The enumeration on a known input, so one that finds nothing, or that reads
# quoted text and here documents as code, cannot pass the comparison below.
known=$(bash "$MEASURE" --loops "$FIX/loops/known.sh" 2>&1 | cut -f 2 | tr '\n' ' ')
check "알려진 입력에서 멈추는 루프만 모든 꼴로 열거한다" "$known" \
  "one_line condition do_below timed_read joined_option through_for calls_pauser innermost in_substitution (main) "

LOOP_FILES=()
while IFS= read -r f; do LOOP_FILES+=("$f"); done <<EOF
$(cd "$repo_root" && ls plugins/cc-cmds/orchestrator/*.sh plugins/cc-cmds/hostq/*.sh plugins/cc-cmds/hooks/stage-cache-keepalive.sh)
EOF
loop_pairs "${LOOP_FILES[@]}" > "$WORK/wait-loops.found"
check "대기 루프를 끝까지 열거한다" "$? $(tr '\n' ' ' < "$WORK/loops.err")" "0 "
if [ -f "$WAIT_LOOPS" ]; then
  awk -F '\t' 'NR > 1 && NF >= 4 { print $1 "\t" $2 }' "$WAIT_LOOPS" | LC_ALL=C sort > "$WORK/wait-loops.listed"
  unlisted=$(loops_differ "$WORK/wait-loops.found" "$WORK/wait-loops.listed")
  if [ -z "$unlisted" ]; then
    ok "대기 루프 열거가 wait-loops.tsv 와 같다 ($(wc -l < "$WORK/wait-loops.found" | tr -d ' ')개)"
  else
    bad "대기 루프 열거" "wait-loops.tsv 와 다르다 — $unlisted"
  fi
  # The comparison can fail: one more file with a loop the list does not hold.
  printf 'poll_more() {\n  until [ -e "$1" ]; do sleep 5; done\n}\n' > "$WORK/more.sh"
  { cat "$WORK/wait-loops.found"; loop_pairs "$WORK/more.sh"; } | LC_ALL=C sort > "$WORK/wait-loops.more"
  check "목록에 없는 대기 루프가 생기면 대조가 그 루프를 짚는다" \
    "$(loops_differ "$WORK/wait-loops.more" "$WORK/wait-loops.found")" "> $WORK/more.sh poll_more "
  badu=$(awk -F '\t' -v units=" $UNITS " 'NR > 1 {
      if ($3 == "제외") { if ($4 == "" || $4 == "-") print $1 " " $2 ": 이유 없음"; next }
      n = split($3, a, ","); if (n == 0) print $1 " " $2 ": 단위 없음"
      for (i = 1; i <= n; i++) if (index(units, " " a[i] " ") == 0) print $1 " " $2 ": " a[i] }' "$WAIT_LOOPS")
  check "wait-loops.tsv 의 셋째 열이 단위 목록의 단위이거나 이유가 붙은 제외다" "$badu" ""
else
  bad "대기 루프 목록" "$WAIT_LOOPS 가 없다"
fi
finish
fi

# ---------------------------------------------------------------------------
# The stub names caught as bash scripts. Host independent, so these run before
# the conditions are compared: a stub whose real binary is a bash script is
# named in the `script-stubs` condition, and a version manager's `shims`
# directory is skipped, so a script there is neither a stub's target nor named.
# ---------------------------------------------------------------------------
mkdir -p "$WORK/wrap" "$WORK/vm/shims"
cat > "$WORK/wrap/sed" <<EOF
#!/usr/bin/env bash
exec $(type -P sed) "\$@"
EOF
chmod +x "$WORK/wrap/sed"
cp "$WORK/wrap/sed" "$WORK/vm/shims/sed"
bash "$MEASURE" --cond > "$WORK/cond-plain.txt" 2>"$WORK/cond-plain.err"
PATH="$WORK/wrap:$PATH" bash "$MEASURE" --cond > "$WORK/cond-wrap.txt" 2>"$WORK/cond-wrap.err"
PATH="$WORK/vm/shims:$PATH" bash "$MEASURE" --cond > "$WORK/cond-vm.txt" 2>"$WORK/cond-vm.err"
case ",$(cond_value "$WORK/cond-wrap.txt" script-stubs)," in
  *,sed,*) ok "bash 스크립트로 잡힌 스텁 이름이 script-stubs 조건에 든다 (sed)" ;;
  *) bad "bash 스크립트로 잡힌 스텁 이름이 script-stubs 조건에 든다" \
       "got '$(cond_value "$WORK/cond-wrap.txt" script-stubs)', want a list holding 'sed'" ;;
esac
plain_ss=$(cond_value "$WORK/cond-plain.txt" script-stubs)
if [ -n "$plain_ss" ]; then
  check "shims 디렉터리의 bash 스크립트는 건너뛰어 script-stubs 조건이 PATH 를 바꾸지 않은 값과 같다" \
    "$(cond_value "$WORK/cond-vm.txt" script-stubs)" "$plain_ss"
else
  bad "script-stubs 조건" "PATH 를 바꾸지 않은 --cond 에 script-stubs 행이 없다"
fi

# ---------------------------------------------------------------------------
# The increment, on fixed counts and intervals. It comes before the conditions
# are compared, because a host whose conditions differ must still judge it.
# ---------------------------------------------------------------------------
INC="$FIX/increment"
# increment <name> <counts> <sources> [<directory>] — one run of the sums, its
# lines in `$WORK/inc.<name>` and its exit code in INC_RC. The directory goes first on
# PATH; `env` finds `bash` there, where this shell would use the one it knows.
increment() {
  env PATH="${4:+$4:}$PATH" bash "$MEASURE" --increment --counts "$2" --sources "$3" > "$WORK/inc.$1" 2>"$WORK/inc.$1.err"
  INC_RC=$?
}
# want_lines <table> <all|judged|printed> — the tool's lines of a want table.
want_lines() {
  awk -F '\t' -v k="$2" '{ out = ($3 == "-") }
    k == "all" || (k == "printed") == out { print "increment." $1 "=" $2 " cap=" $3 (out ? " (출력만)" : "") }' "$1"
}
# over <name> — the states a run says are over their cap, space-joined.
over() { sed -n 's/^increment\.\([^=]*\)=.* 넘음$/\1/p' "$WORK/inc.$1" | tr '\n' ' '; }
# with <counts> <unit> <count>... — the counts with these in place, on stdout.
with() {
  local f=$1 t=" "
  shift
  while [ "$#" -gt 0 ]; do t="$t$1=$2 "; shift 2; done
  awk -v t="$t" '{ i = index(t, " " $1 "="); if (i) { r = substr(t, i + length($1) + 2); sub(/ .*/, "", r); $2 = r } print }' "$f"
}

if [ "$(uname -s)" != Darwin ]; then
  printf '증가분 건너뜀 — Darwin 이 아니다\n'
else
  # Each interval has a value of its own here, so a sum that read one in
  # another's place comes out different.
  increment fixed "$INC/counts" "$INC/sources"
  check "증가분이 모두 상한 안이면 종료 0" "$INC_RC $(tail -n 3 "$WORK/inc.fixed.err" | tr '\n' ' ')" "0 "
  want_lines "$INC/want" judged > "$WORK/inc.judged"
  while IFS= read -r line; do
    s=${line#increment.}; s=${s%%=*}
    check "증가분 $s" "$(grep -F -- "increment.$s=" "$WORK/inc.fixed")" "$line"
  done < "$WORK/inc.judged"
  want_lines "$INC/want" all > "$WORK/inc.want"
  grep '^increment\.' "$WORK/inc.fixed" > "$WORK/inc.got"
  check "셈하는 상태와 출력만 하는 상태가 따로 셈한 표와 줄까지 같다" "$(diff "$WORK/inc.want" "$WORK/inc.got")" ""

  # A tree without the three constants: facts computed each 60 seconds, a wait
  # set derived every turn, and the fleet's child turning each second.
  cp -R "$INC/sources" "$WORK/inc-now" && cp -R "$INC/sources-now/." "$WORK/inc-now/"
  increment now "$INC/counts" "$WORK/inc-now"
  check "상수 셋이 없는 소스의 증가분 — 종료 0" "$INC_RC" "0"
  want_lines "$INC/want-now" all > "$WORK/inc.want"
  grep '^increment\.' "$WORK/inc.now" > "$WORK/inc.got"
  check "상수 셋이 없는 소스는 지금 주기로 셈한다" "$(diff "$WORK/inc.want" "$WORK/inc.got")" ""

  # The edge of a cap. Every interval is 1000 seconds and a derivation 2000, so
  # a count is its own sum in 1/1000 a second. The watchers are 36 and the
  # supervisor 180.
  cp -R "$INC/sources" "$WORK/inc-edge"
  find "$WORK/inc-edge" -type f > "$WORK/inc-edge.files"
  while IFS= read -r f; do
    sed -E -e 's/(refreshInterval = |INTERVAL=|_SECONDS=|_MAX_S = )[0-9.]+/\11000/' \
      -e 's/( v=|- last\)\) -ge |_SECS:-\}" )[0-9]+/\11000/' \
      -e 's/(GATE_RELAY_DERIVE_MAX_SECONDS=)[0-9]+/\12000/' "$f" > "$WORK/edge.part" && cat "$WORK/edge.part" > "$f"
  done < "$WORK/inc-edge.files"
  awk '{ print $1, 0 }' "$INC/counts" > "$WORK/zero"
  # What is only printed is over 5 a second, or 1 for the session, in the same
  # run: the observer's fallback screens, a red base beside a run that waits for
  # something else, two waits at once, a log that grows, a second queued command
  # and a check over two pairs.
  with "$WORK/zero" U58 998 U22 3784 U55 2000 U5 1000 U31 1 U35 5000 U23 1 U32 5000 > "$WORK/at-cap"
  increment at "$WORK/at-cap" "$WORK/inc-edge"
  check "상한과 같은 합은 통과한다 — 종료 0" "$INC_RC $(over at)" "0 "
  check "상한과 같은 세션의 합이 1.000 이다" "$(grep '^increment\.session\.none=' "$WORK/inc.at")" "increment.session.none=1.000 cap=1"
  check "상한과 같은 런의 합이 5.000 이다" "$(grep '^increment\.run\.stage\.no-fifo\.seat=' "$WORK/inc.at")" \
    "increment.run.stage.no-fifo.seat=5.000 cap=5"
  for s in session.live.observer-off=1.002 run.stage.no-fifo.fleet.red-base=5.001 run.stage-ci.no-fifo.seat=5.216 \
           run.stage-growing.no-fifo.seat=6.000 run.queue-two.no-fifo.seat=5.181 run.approval.no-fifo.fleet.two-pairs=5.036; do
    check "출력만 하는 상태는 상한을 넘어도 판정하지 않는다 (${s%%=*})" \
      "$(grep -F -- "increment.${s%%=*}=" "$WORK/inc.at")" "increment.$s cap=- (출력만)"
  done
  with "$WORK/at-cap" U58 999 > "$WORK/counts.part"
  increment session-over "$WORK/counts.part" "$WORK/inc-edge"
  check "세션의 합이 상한을 1/1000 넘으면 종료 1 이고 그 상태만 넘음이다" "$INC_RC $(over session-over)" "1 session.none "
  with "$WORK/at-cap" U22 3785 > "$WORK/counts.part"
  increment run-over "$WORK/counts.part" "$WORK/inc-edge"
  check "런의 합이 상한을 1/1000 넘으면 종료 1 이고 그 셈을 쓰는 상태만 넘음이다" "$INC_RC $(over run-over)" \
    "1 run.stage.no-fifo.seat run.stage.no-fifo.fleet run.queue.no-fifo.seat run.queue.no-fifo.fleet "

  # What cannot be summed is exit 2, never a sum of less.
  grep -v '^U44 ' "$INC/counts" > "$WORK/counts.part"
  increment missing "$WORK/counts.part" "$INC/sources"
  check "받은 셈에 단위가 빠지면 종료 2" "$INC_RC $(grep -c '^increment\.' "$WORK/inc.missing")" "2 0"
  with "$INC/counts" U44 2x > "$WORK/counts.part"
  increment malformed "$WORK/counts.part" "$INC/sources"
  check "받은 셈이 정수가 아니면 종료 2" "$INC_RC $(grep -c '^increment\.' "$WORK/inc.malformed")" "2 0"
  cp -R "$INC/sources" "$WORK/inc-unread"
  grep -v '^readonly GATE_WAIT_POLL_SECONDS=' "$INC/sources/plugins/cc-cmds/orchestrator/gate.sh" \
    > "$WORK/inc-unread/plugins/cc-cmds/orchestrator/gate.sh"
  increment unread "$INC/counts" "$WORK/inc-unread"
  check "간격을 읽지 못하면 종료 2" "$INC_RC $(grep -c '^increment\.' "$WORK/inc.unread")" "2 0"
  cp -R "$INC/sources" "$WORK/inc-uncounted"
  grep -v '^CC_CI_BUDGET_CACHE_SECONDS=' "$INC/sources/plugins/cc-cmds/orchestrator/ci-budget.sh" \
    > "$WORK/inc-uncounted/plugins/cc-cmds/orchestrator/ci-budget.sh"
  increment uncounted "$INC/counts" "$WORK/inc-uncounted"
  check "작업 수를 읽는 간격을 읽지 못하면 종료 2" "$INC_RC $(grep -c '^increment\.' "$WORK/inc.uncounted")" "2 0"
  mkdir -p "$WORK/elsewhere" "$WORK/bash5"
  printf '#!/bin/sh\necho Linux\n' > "$WORK/elsewhere/uname"
  chmod +x "$WORK/elsewhere/uname"
  increment elsewhere "$INC/counts" "$INC/sources" "$WORK/elsewhere"
  check "Darwin 이 아니면 도구가 종료 2 로 끝난다" "$INC_RC $(grep -c '^increment\.' "$WORK/inc.elsewhere")" "2 0"

  # A PATH whose first bash is a newer one: the tool starts itself again under
  # `/bin/bash` and the sums are the same. The stand-in answers with version 5 and
  # runs a script as one that sees version 5; `BASH_ENV` is gone after that, so the
  # bash started again sees its own version.
  printf "BASH_VERSION='5.2.37(1)-release'\nunset BASH_ENV\n" > "$WORK/bash5/env"
  cat > "$WORK/bash5/bash" <<EOF
#!/bin/sh
case "\$1" in
  --version) echo 'GNU bash, version 5.2.37(1)-release'; exit 0 ;;
  -c) case "\$2" in *BASH_VERSION*) echo '5.2.37(1)-release'; exit 0 ;; esac ;;
esac
BASH_ENV="$WORK/bash5/env" exec /bin/bash "\$@"
EOF
  chmod +x "$WORK/bash5/bash"
  printf 'echo "$BASH_VERSION"\n' > "$WORK/bash5/ask.sh"
  check "PATH 맨 앞의 bash 가 버전 5 로 답한다" "$(env PATH="$WORK/bash5:$PATH" bash "$WORK/bash5/ask.sh")" "5.2.37(1)-release"
  increment bash5 "$INC/counts" "$INC/sources" "$WORK/bash5"
  check "PATH 맨 앞의 bash 가 버전 5 여도 /bin/bash 로 다시 띄워 같은 줄을 낸다" \
    "$INC_RC $(diff "$WORK/inc.fixed" "$WORK/inc.bash5")" "0 "

  # This tree, its own units measured. The same states as above are judged, so a
  # state the tool stopped printing fails here too.
  if [ -n "${picked:-}" ]; then
    printf '이 트리의 증가분 건너뜀 — 고른 단위만 잰다\n'
  else
    bash "$MEASURE" --increment > "$WORK/inc.tree" 2>"$WORK/inc.tree.err"
    INC_RC=$?
    check "이 트리의 증가분이 모두 상한 안이면 종료 0" \
      "$INC_RC $(over tree)$([ "$INC_RC" = 0 ] || tail -n 3 "$WORK/inc.tree.err" | tr '\n' ' ')" "0 "
    while IFS="$(printf '\t')" read -r s _ c; do
      [ "$c" != - ] || continue
      line=$(grep -F -- "increment.$s=" "$WORK/inc.tree")
      case "$line" in
        "increment.$s="[0-9]*" cap=$c") line=${line#*=}; ok "이 트리의 증가분 $s — 초당 ${line% *} ≤ $c" ;;
        *) bad "이 트리의 증가분 $s" "got '$line', want 'increment.$s=<상한 이하> cap=$c'" ;;
      esac
    done < "$INC/want"
  fi
fi

# ---------------------------------------------------------------------------
# The measuring conditions. Another host skips every run assertion; a stale
# baseline on this host fails.
# ---------------------------------------------------------------------------
bash "$MEASURE" --cond > "$WORK/cond.now" 2>"$WORK/cond.err"
check "측정 조건을 읽는다" "$?" "0"
awk -F '\t' '$1 == "cond"' "$BASELINE" > "$WORK/cond.base"
check "기준선에 측정 조건 행이 일곱 있다" "$(wc -l < "$WORK/cond.base" | tr -d ' ')" "7"

host=""; stale=""
while IFS="$(printf '\t')" read -r kind key want; do
  now=$(awk -F '\t' -v n="$key" '$2 == n { print $3; exit }' "$WORK/cond.now")
  [ "$now" = "$want" ] && continue
  case "$key" in
    os|bash|script-stubs) host="${host}  ${key}: 기준선 '${want}', 지금 '${now}'
" ;;
    *) stale="${stale}  ${key}: 기준선 '${want}', 지금 '${now}'
" ;;
  esac
done < "$WORK/cond.base"
if [ -n "$host" ]; then
  printf '측정 조건 다름 — 셈 단언 건너뜀\n%s' "$host"
  finish
fi
if [ -n "$stale" ]; then
  bad "측정 조건이 기준선과 같다" "같은 호스트에서 다음이 다르다 — 바꾼 변경이 기준선을 다시 만들지 않았다 ($REGENERATE)
$stale"
  finish
fi
if [ -n "$ROUND" ]; then
  if ! INPUT=$(input_digest 2>"$WORK/digest.err"); then
    bad "측정 입력의 다이제스트" "$(tr '\n' ' ' < "$WORK/digest.err")"
    finish
  fi
fi

# ---------------------------------------------------------------------------
# The run count, on the host the baseline was measured on.
# ---------------------------------------------------------------------------
bash "$MEASURE" --calibrate > "$WORK/cal.txt" 2>"$WORK/cal.err"
check "교정 대상의 셈이 6 이다" "$(field "$WORK/cal.txt" calibrate)" "6"
check "교정 대상의 제자리 exec 표시가 하나다 (sed)" "$(field "$WORK/cal.txt" calibrate.self)" "1"
check "교정 대상의 스텁 줄이 모두 귀속된다" "$(field "$WORK/cal.txt" calibrate.unattributed)" "0"
check "빌트인 파이프라인 교정 줄의 셈이 1 이다 (프로세스 둘 중 printf 요소가 빠진다)" \
  "$(field "$WORK/cal.txt" calibrate.pipeline-builtin)" "1"
check "함수 파이프라인 교정 줄의 셈이 2 이다 (함수 요소는 하위 셸로 센다)" \
  "$(field "$WORK/cal.txt" calibrate.pipeline-function)" "2"
# A test item's watch shims (`<item>.shim/`, first on PATH under the test tree
# and check-push) are bash scripts that fork before they exec the real command.
# A stub that resolved its real binary to one counted those forks as the unit's.
mkdir -p "$WORK/item.shim"
cat > "$WORK/item.shim/sed" <<EOF
#!/usr/bin/env bash
cwd=\$(pwd -P); : "\$cwd"
exec $(type -P sed) "\$@"
EOF
chmod +x "$WORK/item.shim/sed"
PATH="$WORK/item.shim:$PATH" bash "$MEASURE" --calibrate > "$WORK/cal-shim.txt" 2>"$WORK/cal-shim.err"
check "감시 shim 디렉터리가 PATH 앞에 있어도 교정 대상의 셈이 6 이다 (shim 의 하위 셸을 세지 않는다)" \
  "$(field "$WORK/cal-shim.txt" calibrate)" "6"
# A version manager's shims (`<root>/shims/`, pyenv's `python3` among them) are
# bash scripts that hand over to the manager; a stub resolved to one counted
# the shim's and the manager's subshells as the unit's.
PATH="$WORK/vm/shims:$PATH" bash "$MEASURE" --calibrate > "$WORK/cal-vm.txt" 2>"$WORK/cal-vm.err"
check "버전 관리 도구의 shims 디렉터리가 PATH 앞에 있어도 교정 대상의 셈이 6 이다 (shim 의 하위 셸을 세지 않는다)" \
  "$(field "$WORK/cal-vm.txt" calibrate)" "6"
# A loop that pauses with `sleep` and one that pauses with `read -t` are cut at
# the same turn, with work in the turn and without. They are asked of the tool
# itself: a round keeps the units, and these are none.
for t in "pause-sleep 2" "pause-read 0" "pause-sleep-work 6" "pause-read-work 4"; do
  u=${t% *}
  bash "$MEASURE" --unit "$u" > "$WORK/$u.out" 2>"$WORK/$u.err"
  check "정지 꼴 대조 $u 의 셈이 ${t#* } 이다" "$? $(field "$WORK/$u.out" "$u")" "0 ${t#* }"
done
# The positive control reads one file per run its session index lists, so the
# run-count twin counts it three more: a twin that adds runs nothing reads
# would leave the two counts equal and fail this, not pass every unit.
measure_unit runs-control
rc_n=$(field "$WORK/runs-control.out" runs-control) rc_m=$(field "$WORK/runs-control.out" runs-control.runs)
if is_int "$rc_n" && is_int "$rc_m" && [ "$rc_m" = "$((rc_n + 3))" ]; then
  ok "런 수 쌍둥이의 양성 대조가 더한 런 셋만큼 더 센다 ($rc_n → $rc_m)"
else
  bad "런 수 쌍둥이의 양성 대조" "한 런 '$rc_n', 런을 셋 더한 '$rc_m' — 더한 런을 단위가 찾는 자리에 두지 못한다"
fi
check "런 수 쌍둥이의 양성 대조에서 런을 더한 측정도 스텁을 거치지 않은 명령이 없다" \
  "$(field "$WORK/runs-control.out" runs-control.runs.bypass)" "0"

if [ -z "$SCOPED" ]; then
  ahead=""
  for u in $SELECTED; do
    case "$u" in U[1-9]|U1[0-9]|U2[0-2]) continue ;; esac
    grep -q '^[0-9][0-9]* \(no-twin \)\{0,1\}no-runs-twin$' "$BOUNDS_DIR/$u" 2>/dev/null &&
      ! grep -q "^twin$(printf '\t')" "$FIX/runs/spec/$u" && ahead="$ahead $u"
  done
  measure_ahead $ahead
fi

for u in $SELECTED; do
  bf="$BOUNDS_DIR/$u"
  read -r cap rest < "$bf" 2>/dev/null || cap=""
  if ! is_int "$cap"; then
    bad "$u 상한" "상한 파일 $bf 를 읽지 못했다"
    continue
  fi
  # The marks are read token by token, so ` no-runs-twin` alone does not read as
  # ` no-twin` and the other way round.
  mark_twin=0 mark_runs=0
  for tok in ${rest:-}; do
    case "$tok" in
      no-twin) mark_twin=1 ;;
      no-runs-twin) mark_runs=1 ;;
    esac
  done
  twin=0 runs=0
  if [ "$mark_twin" = 0 ] && grep -q "^twin$(printf '\t')" "$FIX/runs/spec/$u"; then twin=1; fi
  if [ "$mark_runs" = 0 ]; then
    if grep -q "^runs-twin$(printf '\t')" "$FIX/runs/spec/$u"; then
      runs=1
    else
      bad "$u 런 수 쌍둥이" "상한에 no-runs-twin 이 없는데 명세에 runs-twin 행이 없다"
    fi
  fi
  set --
  [ "$twin" = 1 ] || set -- "$@" --small-only
  [ "$runs" = 1 ] || set -- "$@" --no-runs-twin
  measure_unit "$u" "$@"
  rc=$?
  if [ "$rc" != 0 ]; then
    bad "$u 측정" "종료 코드 $rc — $(tail -n 3 "$WORK/$u.err" | tr '\n' ' ')"
    continue
  fi
  n=$(field "$WORK/$u.out" "$u")
  check "$u 에서 스텁을 거치지 않은 명령이 없다" "$(field "$WORK/$u.out" "$u.bypass")" "0"
  if [ "$twin" = 1 ]; then
    check "$u 의 셈이 원장을 키워도 같다" "$(field "$WORK/$u.out" "$u.large")" "$n"
    check "$u 에서 원장을 키운 측정도 스텁을 거치지 않은 명령이 없다" "$(field "$WORK/$u.out" "$u.large.bypass")" "0"
  fi
  if [ "$runs" = 1 ]; then
    m=$(field "$WORK/$u.out" "$u.runs") nn=$n
    if [ "$u" = U18 ]; then
      # U18's count is held as U18 less U16, so its twin is too.
      m16=$(field "$WORK/U16.out" U16.runs) n16=$(field "$WORK/U16.out" U16)
      if is_int "$m" && is_int "$m16" && is_int "$n16"; then
        m=$((m - m16)) nn=$((n - n16))
      else
        m="U18 '$m', U16 '$m16'"
      fi
    fi
    if is_int "$m" && is_int "$nn" && [ "$m" = "$nn" ]; then
      ok "$u 런 수 쌍둥이 셈이 같다 ($nn = $m)"
    else
      bad "$u 런 수 쌍둥이" "살아 있는 런을 셋 더한 셈 '$m', 한 런의 셈 '$nn' — 셈이 런 수에 따라 는다"
    fi
    check "$u 에서 런을 더한 측정도 스텁을 거치지 않은 명령이 없다" "$(field "$WORK/$u.out" "$u.runs.bypass")" "0"
  fi
  if [ "$u" = U18 ]; then
    n16=$(field "$WORK/U16.out" U16)
    if ! is_int "$n" || ! is_int "$n16"; then
      bad "U18 상한" "U18 '$n', U16 '$n16' 가 정수가 아니다"
      continue
    fi
    n=$((n - n16)); what="U18 - U16"
  else
    what=$u
  fi
  if is_int "$n" && [ "$n" -le "$cap" ]; then
    ok "$u 셈이 상한 이하다 ($what: $n ≤ $cap)"
  else
    bad "$u 상한" "$what 셈 '$n', 상한 $cap"
  fi
done

# ---------------------------------------------------------------------------
# Every target that rewrites PATH is still counted through the stubs.
# ---------------------------------------------------------------------------
while IFS= read -r line; do
  t=${line#pathrewrite.}; t=${t%%=*}; v=${line#*=}
  [ "$v" = none ] && continue
  u=$(printf '%s\n' "$REWRITE_UNITS" | awk -v t="$t" '$1 == t { print $2; exit }')
  if [ -z "$u" ]; then
    bad "PATH 를 다시 쓰는 대상의 단위 ($t)" "줄 $v 에서 PATH 를 다시 쓰는데 그 대상을 띄우는 단위가 REWRITE_UNITS 에 없다"
    continue
  fi
  case " $SELECTED " in *" $u "*) ;; *) continue ;; esac
  ex=$(field "$WORK/$u.out" "$u.exec"); by=$(field "$WORK/$u.out" "$u.bypass")
  if is_int "$ex" && [ "$ex" -gt 0 ] && [ "$by" = 0 ]; then
    ok "PATH 를 다시 쓰는 $t 의 단위 $u 가 스텁을 거쳐 센다 (스텁 줄 $ex, 우회 0)"
  else
    bad "PATH 를 다시 쓰는 $t 의 단위 $u" "스텁 줄 '${ex}', 우회 '${by}' — 다시 쓰기 뒤의 명령이 스텁을 비켜 셈에서 빠진다"
  fi
done <<EOF
$(grep '^pathrewrite\.' "$WORK/static.txt")
EOF

finish
