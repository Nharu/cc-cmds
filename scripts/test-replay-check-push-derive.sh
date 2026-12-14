#!/usr/bin/env bash
# Test scripts/replay-check-push-derive.py against a small git repository, hand
# written check-push records and a hand written timing record, all built under a
# mktemp directory.
#
# Nothing here reads this repository's own records. Every expected time is
# counted by hand from the timing record below. The rule's part is also held
# against the function it replays: check_push_ci_defers of
# scripts/check-push.sh runs on the same tree and change, and both must keep
# the same goals local.
#
# Usage: bash scripts/test-replay-check-push-derive.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
replay="$script_dir/replay-check-push-derive.py"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR MAKEFLAGS MFLAGS MAKELEVEL

failures=0
passed=0

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 — got '$2', want '$3'"; fi; }
has_line() {
  if grep -qxF -- "$2" "$tmp/out"; then pass "$1"; else fail "$1 — missing line: $2"; fi
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-replay-check-push-derive.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
g() { (cd "$repo" && git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"); }

# ---- fixture repository --------------------------------------------------------
# Five derived goals: g1 is no run/ goal, r.sh has a row with direct targets,
# e.sh a row with none, u.sh no row, and m.sh is a suite the macOS workflow runs.
mkdir -p "$repo/scripts" "$repo/tools" "$repo/data/dir" "$repo/data/mac" "$repo/docs" "$repo/.github/workflows"
(cd "$repo" && git init -q) || { echo "FAIL: fixture repository" >&2; exit 1; }
for f in r u m e; do printf '# %s\n' "$f" > "$repo/tools/$f.sh"; done
printf 'x\n' | tee "$repo/data/in.txt" "$repo/data/direct.txt" "$repo/data/dir/a.txt" "$repo/data/mac/m.txt" \
  "$repo/data/dirx.txt" "$repo/docs/x.md" > /dev/null
printf '# c\n\nrun/tools/r.sh\tdata/direct.txt data/dir/\nrun/tools/e.sh\n' > "$repo/scripts/check-push-ci.tsv"
printf '경로\tlint\tdata/**\n경로\tlint\ttools/*.sh\n경로\tlint\tscripts/**\n경로\tnotify-macos\tdata/mac/**\n' > "$repo/scripts/ci-paths.tsv"
cp "$script_dir/ci-paths.sh" "$repo/scripts/ci-paths.sh"
printf 'jobs:\n  rest-tests:\n    runs-on: x\n' > "$repo/.github/workflows/lint.yml"
printf 'print-darwin-narrow-suites:\n\t@[ ! -f narrow-fail ] || exit 1; cat narrow.txt\n' > "$repo/Makefile"
printf 'tools/m.sh\ntools/other.sh\n' > "$repo/narrow.txt"
g add -A && g commit -q -m base || { echo "FAIL: fixture commit" >&2; exit 1; }
base=$(g rev-parse HEAD)
D="g1,run/tools/r.sh,run/tools/u.sh,run/tools/m.sh,run/tools/e.sh"

# Commits a change of the paths given on top of the base, without moving the
# checked-out tree, and prints the commit.
change() {
  local p
  for p in "$@"; do printf '# changed\n' >> "$repo/$p"; done
  g add -A && g commit -q -m change && g rev-parse HEAD
  g reset -q --hard "$base"
}

# ---- timing record -------------------------------------------------------------
# Goal medians 100 200 300 400 500 600 5000: round(0.9 * 6) is the sixth, so a
# goal with no row (e.sh) costs 600. Section medians 10 20 30 50 70 90 999: a
# section with no row (s3) costs 90. r.sh has three rows whose median is 200.
{
  printf 'make:g1\t100\tx\nmake:run/tools/r.sh\t100\tx\nmake:run/tools/r.sh\t900\tx\nmake:run/tools/r.sh\t200\tx\n'
  printf 'make:run/tools/u.sh\t300\tx\nmake:run/tools/m.sh\t400\tx\nmake:a\t500\tx\nmake:b\t600\tx\nmake:c\t5000\tx\n'
  printf 's1\t50\tx\ns2\t70\tx\ns4\t10\tx\ns5\t20\tx\ns6\t30\tx\ns7\t90\tx\ns8\t999\tx\nbroken\n'
} > "$tmp/timing.tsv"

n=0
# <dir> <at> <commit> <base> <field=value>... — one record.
rec() {
  local dir="$1" at="$2" commit="$3" b="$4"
  shift 4
  n=$((n + 1))
  mkdir -p "$dir"
  { printf 'v=2\ncommit=%s\nat=%s\nbase=%s\n' "$commit" "$at" "$b"; [ "$#" = 0 ] || printf '%s\n' "$@"; } > "$dir/r$n"
}
# <records dir> <args>... — runs the replay in the fixture; output in $tmp/out.
run_replay() {
  local dir="$1"
  shift
  (cd "$repo" && python3 "$replay" --records "$dir" --timing "$tmp/timing.tsv" "$@") > "$tmp/out" 2> "$tmp/err"
}

c_in=$(change data/in.txt)

# ---- which records count ---------------------------------------------------------
d="$tmp/pick"
gone=0123456789012345678901234567890123456789
rec "$d" 2026-01-02T00:00:00Z "$c_in" "$base" "유도목표=$D" "CI몫=없음"
rec "$d" 2026-01-03T00:00:00Z "$c_in" "$base" "유도목표=$D" "CI몫=없음"
rec "$d" 2026-01-01T23:59:59Z "$c_in" "$base" "유도목표=$D" "CI몫=없음"
rec "$d" 2026-01-03T00:00:01Z "$c_in" "$base" "유도목표=$D" "CI몫=없음"
rec "$d" 2026-01-02T01:00:00Z "$c_in" "$base" "CI몫=없음"
rec "$d" 2026-01-02T02:00:00Z "$gone" "$base" "유도목표=$D" "CI몫=없음"
rec "$d" 2026-01-02T03:00:00Z "$c_in" "$gone" "유도목표=$D" "CI몫=없음"
rec "$d" 2026-01-02T04:00:00Z "$c_in" 없음 "유도목표=$D" "CI몫=없음"
run_replay "$d" --since 2026-01-02T00:00:00Z --until 2026-01-03T00:00:00Z
has_line "both ends of the range count, and a record with no derived list does not" "대상 기록 n=2"
has_line "a missing commit is left out with a line" "제외 2026-01-02T02:00:00Z $gone commit=$gone 객체가 없다"
has_line "a missing base is left out with a line" "제외 2026-01-02T03:00:00Z $c_in base=$gone 객체가 없다"
has_line "a record with no base is left out with a line" "제외 2026-01-02T04:00:00Z $c_in base=없음 객체가 없다"
check "nothing else is left out" "$(grep -c '^제외 ' "$tmp/out")" "3"

# ---- the two local lists, the costs and the slots ----------------------------------
# a: old local is g1 100, u 300, m 400, e 600 (r.sh went to CI), sections 50 and
#    90; two slots: 600+100+50 | 400+300+90 -> 790. New local is g1 and m:
#    400 | 100+90+50 -> 400.
# b: no 병렬 field -> four slots: 600 | 400 | 300 | 200+100 -> 600; new 400.
# c: one slot and s1: 1600+50 -> 1650; new 500+50 -> 550.
d="$tmp/model"
rec "$d" 2026-01-02T00:00:00Z "$c_in" "$base" "유도목표=$D" "CI몫=run/tools/r.sh" "sections=s1,s3" "병렬=2"
rec "$d" 2026-01-02T01:00:00Z "$c_in" "$base" "유도목표=$D" "CI몫=없음" "sections=없음"
rec "$d" 2026-01-02T02:00:00Z "$c_in" "$base" "유도목표=$D" "CI몫=없음" "sections=s1" "병렬=1"
run_replay "$d"
kept="새로컬목표=g1(run/ 아님),run/tools/m.sh(macOS 확인)"
has_line "old local list, untimed costs, two slots" "기록 2026-01-02T00:00:00Z $c_in 유도=5 옛로컬=4 새로컬=2 옛모델초=790 새모델초=400 $kept"
has_line "four slots without the field, the median of several rows" "기록 2026-01-02T01:00:00Z $c_in 유도=5 옛로컬=5 새로컬=2 옛모델초=600 새모델초=400 $kept"
has_line "one slot adds everything up" "기록 2026-01-02T02:00:00Z $c_in 유도=5 옛로컬=5 새로컬=2 옛모델초=1650 새모델초=550 $kept"
: > "$tmp/empty.tsv"
(cd "$repo" && python3 "$replay" --records "$d" --timing "$tmp/empty.tsv") > "$tmp/out" 2>&1
has_line "an empty timing record costs 600 a goal and 60 a section" "기록 2026-01-02T02:00:00Z $c_in 유도=5 옛로컬=5 새로컬=2 옛모델초=3060 새모델초=1260 $kept"

# ---- p90 and the verdicts --------------------------------------------------------
# Ten records with five derived goals: eight like b (600 / 400), one like c
# (1650 / 550) and one slot with s8 (2599 / 1499). The ninth of ten is c's, so
# the p90s are 27.5 and 9.2 minutes and the ratio 550 / 1650. An eleventh record
# with one derived goal stays outside the floor of five.
verdict_records() {  # <dir> <field=value added to every other record>...
  local dir="$1" i
  shift
  for i in 1 2 3 4; do rec "$dir" "2026-01-02T00:00:0${i}Z" "$c_in" "$base" "유도목표=$D" "CI몫=없음" "포화=10/1500"; done
  for i in 5 6 7 8; do rec "$dir" "2026-01-02T00:00:0${i}Z" "$c_in" "$base" "유도목표=$D" "CI몫=없음" "$@"; done
  rec "$dir" 2026-01-02T01:00:00Z "$c_in" "$base" "유도목표=$D" "CI몫=없음" "sections=s1" "병렬=1" "포화=10/1500"
  rec "$dir" 2026-01-02T02:00:00Z "$c_in" "$base" "유도목표=$D" "CI몫=없음" "sections=s8" "병렬=1" "포화=10/1500"
  rec "$dir" 2026-01-02T03:00:00Z "$c_in" "$base" "유도목표=run/tools/u.sh" "CI몫=없음" "sections=s8" "병렬=1" "포화=10/1500"
}
verdict_records "$tmp/verdict"
run_replay "$tmp/verdict" --min-derived 5 --min-records 10 --max-ratio 0.34 --max-median-local 2; rc=$?
check "within both lines: exit 0" "$rc" "0"
has_line "records counted" "대상 기록 n=11"
has_line "records at the floor" "유도>=5 n=10"
has_line "old p90 is the ninth of ten" "옛 모델 p90 분=27.5"
has_line "new p90 is the ninth of ten" "새 모델 p90 분=9.2"
has_line "ratio" "비=0.333"
has_line "median of the new local goals" "새 로컬 유도 중앙값=2"
has_line "records with no unattended mark" "무인 표시 없음 n=4"
has_line "verdict: pass" "판정: 통과"
grep -v -e '^무인 표시 없음 ' "$tmp/out" > "$tmp/out.some-unmarked"
run_replay "$tmp/verdict" --min-derived 5 --min-records 10 --max-ratio 0.33; rc=$?
check "over the ratio: exit 1" "$rc $(tail -n 1 "$tmp/out")" "1 판정: 실패"
run_replay "$tmp/verdict" --min-derived 5 --min-records 10 --max-median-local 1; rc=$?
check "over the median: exit 1" "$rc $(tail -n 1 "$tmp/out")" "1 판정: 실패"
run_replay "$tmp/verdict" --min-derived 5 --min-records 11; rc=$?
check "too few records: exit 2" "$rc $(tail -n 1 "$tmp/out")" "2 판정: 판정불가"
run_replay "$tmp/verdict"; rc=$?
check "no record at the default floor of 70: exit 2" "$rc $(tail -n 1 "$tmp/out")" "2 판정: 판정불가"
verdict_records "$tmp/marked" "포화=10/1500"
run_replay "$tmp/marked" --min-derived 5 --min-records 10 --max-ratio 0.34 --max-median-local 2; rc=$?
has_line "every record marked" "무인 표시 없음 n=0"
check "the mark changes neither the records nor the verdict" "$rc $(grep -v -e '^무인 표시 없음 ' "$tmp/out")" "0 $(cat "$tmp/out.some-unmarked")"

# ---- the rule against the shipped one --------------------------------------------
# The shipped functions, without the command at the end of the script.
mkdir -p "$tmp/shipped"
sed '/^# --- main ---/,$d' "$script_dir/check-push.sh" > "$tmp/shipped/check-push.sh"
cp "$script_dir/test-tree.sh" "$script_dir/test-slots.sh" "$script_dir/test-reuse.sh" "$tmp/shipped/"
# The goals check_push_ci_defers keeps local for commit $1.
shipped_local() {
  (
    # shellcheck source=/dev/null
    . "$tmp/shipped/check-push.sh"
    unset CC_TEST_TREE_MAKE
    cd "$repo" || exit 1
    TT_WORK="$repo" CC_PIPELINE_RUN_ID=t CP_DERIVED="$D" out=""
    CP_CHANGED_LIST=$(git diff --name-only --no-renames "$base" "$1")
    for goal in $(printf '%s' "$D" | tr ',' ' '); do
      check_push_ci_defers "$goal" "" "$base" "$1" || out="${out:+$out,}$goal"
    done
    printf '%s' "${out:-없음}"
  )
}
# <name> <commit> <goals kept local> — both rules keep exactly those goals.
agree() {
  local d="$tmp/agree$n" got
  rec "$d" 2026-01-02T00:00:00Z "$2" "$base" "유도목표=$D" "CI몫=없음"
  run_replay "$d"
  got=$(sed -n 's/^기록 .* 새로컬목표=//p' "$tmp/out" | sed 's/([^)]*)//g')
  check "rule: $1" "$got" "$3"
  check "shipped rule: $1" "$(shipped_local "$2")" "$3"
}
agree "no row, a row with no target, entry script unchanged -> CI; not run/, macOS suite -> local" "$c_in" "g1,run/tools/m.sh"
agree "entry script changed -> local" "$(change tools/u.sh)" "g1,run/tools/u.sh,run/tools/m.sh"
agree "direct target changed -> local" "$(change data/direct.txt)" "g1,run/tools/r.sh,run/tools/m.sh"
agree "a path under a prefix target changed -> local" "$(change data/dir/a.txt)" "g1,run/tools/r.sh,run/tools/m.sh"
agree "a path that only continues the prefix's name -> CI" "$(change data/dirx.txt)" "g1,run/tools/m.sh"
agree "the list changed -> local for the goals it lists" "$(change scripts/check-push-ci.tsv)" "g1,run/tools/r.sh,run/tools/m.sh,run/tools/e.sh"
agree "macOS suite, notify-macos runs -> CI" "$(change data/mac/m.txt)" "g1"
agree "the lint workflow does not run -> all local" "$(change docs/x.md)" "$D"
: > "$repo/narrow-fail"
agree "the suite list fails -> all local" "$c_in" "$D"
rm -f "$repo/narrow-fail"
: > "$repo/narrow.txt"
agree "the suite list is empty -> all local" "$c_in" "$D"
g checkout -q -- narrow.txt
rm -f "$repo/scripts/check-push-ci.tsv"
agree "the list cannot be read -> all local" "$c_in" "$D"
g checkout -q -- scripts/check-push-ci.tsv

# ---- default places and usage errors -----------------------------------------------
cp -R "$tmp/model" "$repo/.git/cc-cmds-check-push"
cp "$tmp/timing.tsv" "$repo/.git/cc-cmds-gate-timing.tsv"
(cd "$repo/tools" && python3 "$replay") > "$tmp/out" 2>&1
has_line "the defaults are under the common git directory" "대상 기록 n=3"
(cd "$repo" && python3 "$replay" --since yesterday) > "$tmp/out" 2>&1
check "a time that cannot be read is a usage error" "$?" "2"
run_replay "$tmp/nowhere"
check "a records directory that is not there is a usage error" "$? $(cat "$tmp/out")" "2 "

echo "test-replay-check-push-derive: $passed passed, $failures failed"
[ "$failures" -eq 0 ]
