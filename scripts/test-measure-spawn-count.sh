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
#     loop of the orchestrator (below) is listed in `wait-loops.tsv` with the
#     unit that measures it or the reason none does.
#   - With `--runs`, the RUN count. It depends on the host, so it is asserted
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
#     every unit counts no more than its bound, no command the trap saw run by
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
# A WAITING LOOP is a `while :; do` or `while true; do` of a file under
# `plugins/cc-cmds/orchestrator/`, from its head line to the `done` at the
# same indentation, whose lines other than comments hold `sleep`, a `read`
# with `-t`, `$(date`, `date -u`, `date +`, `SECONDS`, a `*_is_live` call or
# `kill -0`. Each is a `<file> <function>` pair (`(main)` at a script's top
# level), and `wait-loops.tsv` lists exactly those pairs, each with the unit
# list (comma-separated) that measures it or `제외` and the reason.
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
#     scope line that reads `판정 22/22`. Exit 0 alone says only that what this
#     run selected passed; a host whose conditions differ also exits 0, with
#     `판정 0/22`.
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
UNITS="U1 U2 U3 U4 U5 U6 U7 U8 U9 U10 U11 U12 U13 U14 U15 U16 U17 U18 U19 U20 U21 U22"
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
  bash "$MEASURE" --unit "$u" "$@" > "$WORK/$u.out" 2>"$WORK/$u.err"
  rc=$?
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
# Every waiting loop of the orchestrator is listed with the unit that measures
# it, or excluded with a reason: a new loop that polls a live stage is a cost
# no bound holds until it is listed.
( cd "$repo_root" && for f in plugins/cc-cmds/orchestrator/*.sh; do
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
  done ) | LC_ALL=C sort > "$WORK/wait-loops.found"
if [ -f "$WAIT_LOOPS" ]; then
  awk -F '\t' 'NR > 1 && NF >= 4 { print $1 "\t" $2 }' "$WAIT_LOOPS" | LC_ALL=C sort > "$WORK/wait-loops.listed"
  if cmp -s "$WORK/wait-loops.found" "$WORK/wait-loops.listed"; then
    ok "대기 루프 열거가 wait-loops.tsv 와 같다 ($(wc -l < "$WORK/wait-loops.found" | tr -d ' ')개)"
  else
    bad "대기 루프 열거" "wait-loops.tsv 와 다르다 — $(diff "$WORK/wait-loops.listed" "$WORK/wait-loops.found" | grep '^[<>]' | tr '\t\n' ' ')"
  fi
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
cond_value() { awk -F '\t' -v n="$2" '$1 == "cond" && $2 == n { print $3; exit }' "$1"; }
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
  bad "측정 조건이 기준선과 같다" "같은 호스트에서 다음이 다르다 — 바꾼 변경이 기준선을 다시 만들지 않았다 (bash scripts/measure-spawn-count.sh --baseline)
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
