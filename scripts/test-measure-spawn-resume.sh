#!/usr/bin/env bash
# Test the unit selection and the resumable rounds of
# scripts/test-measure-spawn-count.sh.
#
# The real run count takes hours on a loaded host, so it is not run here. The
# suite under test finds every path from its own place, so a copy of it in a
# scratch repository, beside a stand-in `measure-spawn-count.sh`, is the same
# code with a tool that answers at once. The stand-in writes each call to a
# file, and what was measured again is read from that file, not from the
# suite's own words. Its `--cond` prints the copied baseline's condition rows,
# so the run assertions are reached on every host, and names a bash script
# found as `sed` outside a `shims` directory in `script-stubs`, as the tool does.
# Its `--increment` is the tool's own, which measures nothing on the numbers the
# suite gives it; a second call on the same numbers and sources reads back the
# first one's lines, because the suite runs here dozens of times. Asked for the
# tree's own increment, which the tool would measure, it prints the sums of the
# suite's `want` table in the tool's form and ends 0.
#
#   1. a run killed while it measures U8 is finished by the next run of its
#      round, which measures U8 to U69 and judges every unit;
#   2. `--units` measures the units it names, and U16 with U18, and a round
#      measured in parts is finished by `--runs --round`;
#   3. a kept result is not used once an input changed, and is after a commit of
#      the same bytes;
#   4. the verdict is made again from the kept count and the present bound;
#   5. a round does not read another round's results;
#   6. `--runs` alone measures everything each time, the units without a twin
#      side by side, keeps nothing, calls no git and prints only its verdicts and
#      its summary;
#   7. a damaged record and a failed measurement are measured again;
#   8. an input that changes during a measurement ends the run;
#   9. the assertions that read across units hold on kept results, and fail on
#      kept counts that break them;
#  10. a malformed call exits 2 before the tool is called;
#  11. only a round unused for 14 days is removed;
#  12. a host or a baseline whose conditions differ judges no unit.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
. "$script_dir/wait-fixture.sh"

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-measure-resume-test.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT
WORK=$(cd "$WORK" && pwd -P) || exit 2

# The scratch repository answers for itself: no inherited repository, no
# personal configuration, and no repository above the scratch directory. A
# killed suite cannot remove its own scratch directory, so it is made in here.
for v in ${!GIT_@}; do unset "$v"; done
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$WORK"
mkdir -p "$WORK/tmp" "$WORK/bin"
export TMPDIR="$WORK/tmp"

R="$WORK/repo"
SUITE="$R/scripts/test-measure-spawn-count.sh"
FIX="$R/tests/fixtures/measure-spawn-count"
STORE="$R/.git/cc-cmds-measure-spawn"
TARGET="$R/plugins/cc-cmds/orchestrator/target.sh"
ALL="U1 U2 U3 U4 U5 U6 U7 U8 U9 U10 U11 U12 U13 U14 U15 U16 U17 U18 U19 U20 U21 U22 U23 U24 U25 U26 U27 U28 U29 U30 U31 U32 U33 U34 U35 U36 U37 U38 U39 U40 U41 U42 U43 U44 U45 U46 U47 U48 U49 U50 U51 U52 U53 U54 U55 U56 U57 U58 U59 U60 U61 U62 U63 U64 U65 U66 U67 U68 U69"
mkdir -p "$R/scripts" "$FIX/runs" "$R/plugins/cc-cmds/orchestrator"
cp "$script_dir/test-measure-spawn-count.sh" "$SUITE"
cp "$repo_root/tests/fixtures/measure-spawn-count/baseline.tsv" "$FIX/baseline.tsv"
cp -R "$repo_root/tests/fixtures/measure-spawn-count/bounds" "$FIX/bounds"
# The checks below name counts and bounds of these three units as numbers. The
# committed bounds move with the work they bound, so the scratch copy gets its own.
printf '54\n' > "$FIX/bounds/U1"
printf '130\n' > "$FIX/bounds/U16"
printf '45\n' > "$FIX/bounds/U18"
cp -R "$repo_root/tests/fixtures/measure-spawn-count/runs/spec" "$FIX/runs/spec"
cp -R "$repo_root/tests/fixtures/measure-spawn-count/increment" "$FIX/increment"
printf 'echo target\n' > "$TARGET"

# What the stand-in is told sits outside the repository, where no input digest
# sees it: `caps/` the counts it prints, `cond` other condition rows, and
# `hang`, `fail` and `touch` the unit each of those happens to. `sums/` keeps the
# increments already worked out, and REAL_MEASURE is the tool that works them out.
export FAKE_CTL="$WORK/ctl" REAL_MEASURE="$script_dir/measure-spawn-count.sh"
mkdir -p "$FAKE_CTL/sums"
cp -R "$FIX/bounds" "$FAKE_CTL/caps"
cat > "$R/scripts/measure-spawn-count.sh" <<'FAKE'
#!/usr/bin/env bash
root=$(cd "$(dirname "$0")/.." && pwd)
printf '%s\n' "$*" >> "$FAKE_CTL/calls"
told() { [ -f "$FAKE_CTL/$1" ] && [ "$(cat "$FAKE_CTL/$1")" = "$2" ]; }
cap() { local n _; read -r n _ < "$FAKE_CTL/caps/$1"; printf '%s' "$n"; }
case "$1" in
  --static)
    for t in orchestrator/gate.sh hooks/gate-pretool.sh orchestrator/statusline.sh \
             orchestrator/run-pane.sh orchestrator/notify-focus.sh; do
      printf 'pathrewrite.plugins/cc-cmds/%s=10\n' "$t"
    done
    printf 'pathrewrite.plugins/cc-cmds/orchestrator/watch.sh=none\n'
    exit 0 ;;
  --cond)
    if [ -f "$FAKE_CTL/cond" ]; then rows=$(cat "$FAKE_CTL/cond")
    else rows=$(awk -F '\t' '$1 == "cond"' "$root/tests/fixtures/measure-spawn-count/baseline.tsv"); fi
    # The suite puts a bash script named sed first on PATH and expects it named
    # in `script-stubs`, and puts the same script in a `shims` directory and
    # expects it skipped, so the stand-in follows that one rule of the tool.
    s=
    IFS=: read -ra dirs <<< "$PATH"
    for d in "${dirs[@]}"; do
      case "$d" in */shims|*/shims/) continue ;; esac
      [ -x "$d/sed" ] && { s="$d/sed"; break; }
    done
    l=
    [ -n "$s" ] && IFS= read -r -n 256 l < "$s"
    if [ "$l" = '#!/usr/bin/env bash' ]; then
      rows=$(printf '%s\n' "$rows" |
        awk -F '\t' 'BEGIN { OFS = "\t" } $1 == "cond" && $2 == "script-stubs" { $3 = "sed" } { print }')
    fi
    printf '%s\n' "$rows"
    exit 0 ;;
  --calibrate)
    printf 'calibrate=6\ncalibrate.self=1\ncalibrate.unattributed=0\n'
    printf 'calibrate.pipeline-builtin=1\ncalibrate.pipeline-function=2\n'
    exit 0 ;;
  --increment)
    if [ "$#" = 1 ]; then
      awk -F '\t' '{ print "increment." $1 "=" $2 " cap=" $3 ($3 == "-" ? " (출력만)" : "") }' \
        "$root/tests/fixtures/measure-spawn-count/increment/want"
      exit 0
    fi
    # Called as `--increment --counts <file> --sources <directory>`. The host the
    # call sees is part of the key: the suite stands in another system and another
    # bash. The key leaves the paths out, which every run of the suite makes anew.
    # The lines that name them are the first run's, and the suite reads no path there.
    key=$( { uname -s; printf '%s\n' "$BASH_VERSION"; cat "$3"
             cd "$5" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s\n' "$f"; cat "$f"; done
           } | cksum) || exit 2
    kept="$FAKE_CTL/sums/${key// /-}"
    if [ ! -f "$kept.rc" ]; then
      env -u GIT_TRACE bash "$REAL_MEASURE" "$@" > "$kept.out.$$" 2> "$kept.err.$$"
      printf '%s\n' "$?" > "$kept.rc.$$"
      mv "$kept.out.$$" "$kept.out" && mv "$kept.err.$$" "$kept.err" && mv "$kept.rc.$$" "$kept.rc" || exit 2
    fi
    cat "$kept.out"; cat "$kept.err" >&2
    exit "$(cat "$kept.rc")" ;;
  --unit) ;;
  *) exit 2 ;;
esac
u=$2; shift 2
if told hang "$u"; then
  printf '%s\n' "$$" > "$FAKE_CTL/hung.part" && mv "$FAKE_CTL/hung.part" "$FAKE_CTL/hung"
  while [ ! -e "$FAKE_CTL/release" ] && kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 0.1; done
  exit 1
fi
if told fail "$u"; then printf 'stand-in failure\n' >&2; exit 3; fi
if told touch "$u"; then printf 'echo moved\n' >> "$root/plugins/cc-cmds/orchestrator/target.sh"; fi
small=0 noruns=0
for a in "$@"; do
  case "$a" in --small-only) small=1 ;; --no-runs-twin) noruns=1 ;; *) exit 2 ;; esac
done
case "$u" in
  runs-control) n=5 m=8 ;;
  pause-sleep) n=2 m=2 ;;
  pause-read) n=0 m=0 ;;
  pause-sleep-work) n=6 m=6 ;;
  pause-read-work) n=4 m=4 ;;
  U18) n=$(( $(cap U16) + $(cap U18) )); m=$n ;;
  *) n=$(cap "$u"); m=$n ;;
esac
printf '%s=%s\n%s.exec=10\n%s.bypass=0\n' "$u" "$n" "$u" "$u"
[ "$small" = 1 ] || printf '%s.large=%s\n%s.large.bypass=0\n' "$u" "$n" "$u"
[ "$noruns" = 1 ] || printf '%s.runs=%s\n%s.runs.bypass=0\n' "$u" "$m" "$u"
FAKE
( cd "$R" && git init -q && git config user.email t@example.invalid && git config user.name t &&
    git add -A && git commit -q -m first ) > "$WORK/git.log" 2>&1
check "임시 레포를 만든다" "$?" 0

# suite <argument>... — one run of the copied suite: RC, `$WORK/out`,
# `$WORK/err`, and CALLED, the units the stand-in was asked to measure. The
# `pause-*` controls are no units: every run asks for them, whatever it kept.
suite() {
  : > "$FAKE_CTL/calls"
  bash "$SUITE" "$@" > "$WORK/out" 2> "$WORK/err"
  RC=$?
  read_calls
}
read_calls() { CALLED=$(awk '$1 == "--unit" && $2 !~ /^pause-/ { printf "%s%s", s, $2; s = " " }' "$FAKE_CTL/calls"); }
# has <file> <text> — 0 or 1, the text as it is.
has() { if grep -qF -- "$2" "$1"; then echo 1; else echo 0; fi; }
# record <round> <unit> — the one record of that name in the round, or nothing.
record() { find "$STORE/$1" -type f -name "$2" 2>/dev/null; }
# alter <file> <sed expression>
alter() { sed "$2" "$1" > "$WORK/alter" && cat "$WORK/alter" > "$1"; }

# 1. a killed run is resumed
printf 'U8\n' > "$FAKE_CTL/hang"
: > "$FAKE_CTL/calls"
bash "$SUITE" --runs --round cut > "$WORK/cut.out" 2>&1 &
pid=$!
if wait_until test -s "$FAKE_CTL/hung"; then ok "U8 을 재는 자리까지 간다"; else bad "U8 을 재는 자리까지 간다" "$(tail -n 5 "$WORK/cut.out")"; fi
kill -9 "$pid"
wait_pid_gone "$pid" 2>/dev/null
check "끊긴 실행은 요약 줄을 내지 못했다" "$(has "$WORK/cut.out" 'test-measure-spawn-count: ')" 0
: > "$FAKE_CTL/release"
[ ! -s "$FAKE_CTL/hung" ] || wait_pid_gone "$(cat "$FAKE_CTL/hung")"
rm -f "$FAKE_CTL/hang" "$FAKE_CTL/hung" "$FAKE_CTL/release"
read_calls
check "끊긴 실행은 양성 대조와 U1~U8 을 재기 시작했다" "$CALLED" "runs-control U1 U2 U3 U4 U5 U6 U7 U8"
suite --runs --round cut
check "이어 잰 실행은 U8~U69 만 잰다" "$CALLED" "U8 ${ALL#* U8 }"
check "이어 잰 실행 — 종료 0" "$RC" 0
check "이어 잰 실행 — 69개를 모두 판정한다" "$(has "$WORK/out" '범위: 판정 69/69 ')" 1
check "이어 잰 실행 — 다시 쓴 단위를 적는다" "$(has "$WORK/out" '다시 쓴 단위 U1,U2,U3,U4,U5,U6,U7 ·')" 1
check "이어 잰 실행 — 다시 쓴 결과마다 잰 시각을 적는다" "$(grep -cE '^다시 쓴 결과: [^ ]+ \(잰 시각 [0-9T:Z-]+\)$' "$WORK/out")" 8
check "이어 잰 실행 — 보존 자리를 적는다" "$(has "$WORK/out" "보존 자리: $STORE/cut")" 1
check "범위 줄은 요약 줄 바로 앞이다" "$(tail -n 2 "$WORK/out" | sed 's/^\(범위\): .*/\1/; s/: .*//' | tr '\n' ' ')" "범위 test-measure-spawn-count "

# 9. the assertions across units, on kept results alone
suite --runs --round cut
check "다 잰 회차를 다시 돌리면 아무것도 재지 않는다" "$CALLED" ""
check "다 잰 회차 — 종료 0" "$RC" 0
for t in "U18 셈이 상한 이하다 (U18 - U16: 45 ≤ 45)" "U18 런 수 쌍둥이 셈이 같다 (45 = 45)" \
         "런 수 쌍둥이의 양성 대조가 더한 런 셋만큼 더 센다 (5 → 8)"; do
  check "다시 쓴 결과로 통과한다: $t" "$(has "$WORK/out" "PASS: $t")" 1
done
check "다시 쓴 결과로 PATH 다시 쓰기 단언 다섯이 통과한다" "$(grep -c '^PASS: PATH 를 다시 쓰는 ' "$WORK/out")" 5
alter "$(record cut U16)" 's/^U16\.runs=.*/U16.runs=131/'
alter "$(record cut U18)" 's/^U18=.*/U18=176/'
alter "$(record cut runs-control)" 's/^runs-control\.runs=.*/runs-control.runs=5/'
for u in U5 U6 U7 U8 U15; do alter "$(record cut "$u")" "s/^$u\\.exec=.*/$u.exec=0/"; done
suite --runs --round cut --units U5,U6,U7,U8,U15,U18
check "셈이 어긋난 레코드 — 다시 재지 않는다" "$CALLED" ""
check "셈이 어긋난 레코드 — 종료 1" "$RC" 1
for t in "U18 상한" "U18 런 수 쌍둥이" "런 수 쌍둥이의 양성 대조"; do
  check "셈이 어긋난 레코드로 실패한다: $t" "$(has "$WORK/err" "FAIL: $t — ")" 1
done
check "셈이 어긋난 레코드로 PATH 다시 쓰기 단언 다섯이 실패한다" "$(grep -c '^FAIL: PATH 를 다시 쓰는 ' "$WORK/err")" 5

# 2. the selection
suite --runs --units U3,U1,U3
check "--units 는 고른 단위와 양성 대조만 목록 순서로 한 번씩 잰다" "$CALLED" "runs-control U1 U3"
check "--units — 종료 0" "$RC" 0
left=${ALL#U1 U2 U3 }
check "--units — 범위 줄" "$(grep '^범위: ' "$WORK/out")" \
  "범위: 판정 2/69 · 새로 잰 단위 U1,U3 · 다시 쓴 단위 없음 · 남은 단위 U2,${left// /,}"
check "--units — 고르지 않은 단위의 PATH 단언을 판정하지 않는다" "$(cat "$WORK/out" "$WORK/err" | grep -c 'PATH 를 다시 쓰는 ')" 0
suite --runs --round parts --units U18
check "U18 을 고르면 U16 을 함께 잰다" "$CALLED" "runs-control U16 U18"
check "U16 을 함께 고른 것을 알린다" "$(has "$WORK/out" 'U16 을 함께 고릅니다')" 1
check "U18 만 고른 실행 — 종료 0" "$RC" 0
suite --units U1,U2,U3,U4,U5,U6,U7,U8,U9,U10 2>/dev/null
check "--runs 없이 준 --units 는 종료 2" "$RC" 2
suite --runs --units U10,U9,U8,U7,U6,U5,U4,U3,U2,U1 --round parts
check "나눠 잰 둘째 실행은 양성 대조를 다시 쓴다" "$CALLED" "U1 U2 U3 U4 U5 U6 U7 U8 U9 U10"
suite --runs --round parts
check "나눠 잰 회차를 마무리하면 남은 단위만 잰다" "$CALLED" "U11 U12 U13 U14 U15 U17 ${ALL#* U18 }"
check "나눠 잰 회차의 마무리 — 종료 0" "$RC" 0
check "나눠 잰 회차의 마무리 — 69개를 모두 판정한다" "$(has "$WORK/out" '범위: 판정 69/69 ')" 1

# 3. the measured input
one() { suite --runs --round input --units U1; }
fresh() { check "$1 — 보존 결과를 쓰지 않는다" "$CALLED" "runs-control U1"; }
kept()  { check "$1 — 보존 결과를 쓴다" "$CALLED" ""; }
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/adb"; chmod +x "$WORK/bin/adb"
HOST_PATH=$PATH
PATH="$WORK/bin:$HOST_PATH"
one; fresh "새 회차"
one; kept "같은 입력"
printf 'echo changed\n' >> "$TARGET"
one; fresh "측정 대상의 내용을 바꾼 뒤"
( cd "$R" && git add -A && git commit -q -m second ) > "$WORK/git.log" 2>&1
check "바꾼 내용을 커밋한다" "$?" 0
one; kept "같은 내용을 커밋만 한 뒤"
chmod +x "$TARGET"
one; fresh "측정 대상의 실행 비트를 바꾼 뒤"
printf 'x\n' > "$R/plugins/cc-cmds/orchestrator/new.sh"
one; fresh "추적하지 않는 파일을 측정 대상에 더한 뒤"
rm -f "$TARGET"
one; fresh "추적하는 측정 대상을 지운 뒤"
printf '# changed\n' >> "$FIX/runs/spec/U2"
one; fresh "픽스처를 바꾼 뒤"
printf '# changed\n' >> "$R/scripts/measure-spawn-count.sh"
one; fresh "측정 도구를 바꾼 뒤"
alter "$FIX/baseline.tsv" 's/^\(cond.u8-caller.\).*/\1other/'
one; fresh "측정 조건을 바꾼 뒤"
printf '# changed\n' >> "$WORK/bin/adb"
one; fresh "스텁 이름의 실제 바이너리를 바꾼 뒤"
mkdir -p "$WORK/item.shim"; cp "$WORK/bin/adb" "$WORK/item.shim/adb"; printf '# shim\n' >> "$WORK/item.shim/adb"
PATH="$WORK/item.shim:$WORK/bin:$HOST_PATH"
one; kept "감시 shim 디렉터리를 PATH 앞에 둔 뒤"
PATH="$WORK/bin:$HOST_PATH"
HOST_HOME=${HOME:-}
export HOME="$WORK/home"
one; fresh "HOME 을 바꾼 뒤"
export HOME="$HOST_HOME"
one; kept "HOME 을 되돌린 뒤"
PATH=$HOST_PATH
one
cp "$FIX/bounds/U1" "$WORK/bound.U1"
printf '54 no-twin\n' > "$FIX/bounds/U1"
one
check "측정 인자가 달라진 단위만 다시 잰다" "$(grep '^--unit U' "$FAKE_CTL/calls")" "--unit U1 --small-only"
cat "$WORK/bound.U1" > "$FIX/bounds/U1"

# 4. the verdict is not kept
suite --runs --round verdict --units U1
check "상한 안의 셈 — 종료 0" "$RC" 0
printf '53\n' > "$FIX/bounds/U1"
suite --runs --round verdict --units U1
check "상한만 낮춘 뒤 — 다시 재지 않는다" "$CALLED" ""
check "상한만 낮춘 뒤 — 종료 1" "$RC" 1
check "상한만 낮춘 뒤 — U1 이 상한에서 실패한다" "$(has "$WORK/err" "FAIL: U1 상한 — U1 셈 '54', 상한 53")" 1
cat "$WORK/bound.U1" > "$FIX/bounds/U1"
printf '60\n' > "$FAKE_CTL/caps/U1"
suite --runs --round over --units U1
check "상한을 넘긴 셈 — 종료 1" "$RC" 1
suite --runs --round over --units U1
check "상한을 넘긴 셈은 같은 회차에서 다시 재지 않는다" "$CALLED" ""
check "상한을 넘긴 셈은 같은 회차에서 실패로 남는다" "$RC" 1
cat "$WORK/bound.U1" > "$FAKE_CTL/caps/U1"

# 5. the rounds are apart
suite --runs --round verdict.2 --units U1
check "다른 회차는 처음부터 잰다" "$CALLED" "runs-control U1"
cat "$(record over U1)" > "$(record verdict.2 U1)"
suite --runs --round verdict.2 --units U1
check "다른 회차의 레코드를 옮겨 놓아도 쓰지 않는다" "$CALLED" "U1"
check "다른 회차의 레코드를 옮겨 놓은 뒤 — 종료 0" "$RC" 0

# 6. `--runs` alone
alone() {
  # alone <label>
  rm -f "$WORK/trace"
  GIT_TRACE="$WORK/trace" suite --runs
  # Units measured side by side are asked for in no fixed order, so the calls are
  # compared as a sorted list, which still shows a unit measured twice.
  check "$1 — 양성 대조와 69개를 한 번씩 모두 잰다" \
    "$(printf '%s\n' $CALLED | LC_ALL=C sort | tr '\n' ' ')" "$(printf '%s\n' runs-control $ALL | LC_ALL=C sort | tr '\n' ' ')"
  check "$1 — 종료 0" "$RC" 0
  check "$1 — git 을 부르지 않는다" "$([ -s "$WORK/trace" ] && echo 1 || echo 0)" 0
  # Anywhere but on Darwin the increment is one line that says it is skipped.
  check "$1 — PASS 줄과 요약 줄만 낸다" \
    "$(awk -v os="$(uname -s)" '!/^PASS: / && !/^test-measure-spawn-count: [0-9]+ passed, 0 failed$/ &&
        !(os != "Darwin" && $0 == "증가분 건너뜀 — Darwin 이 아니다")' "$WORK/out" "$WORK/err")" ""
}
mv "$STORE" "$WORK/store.kept"
alone "보존 자리가 없을 때 첫 --runs"
alone "보존 자리가 없을 때 둘째 --runs"
check "--runs 단독은 보존 자리를 만들지 않는다" "$([ -e "$STORE" ] && echo 1 || echo 0)" 0
suite --runs --units U1
check "--units 만 준 실행도 보존 자리를 만들지 않는다" "$([ -e "$STORE" ] && echo 1 || echo 0)" 0
mv "$WORK/store.kept" "$STORE"
( cd "$STORE" && find . | LC_ALL=C sort ) > "$WORK/store.before"
alone "보존 결과가 있을 때 첫 --runs"
alone "보존 결과가 있을 때 둘째 --runs"
( cd "$STORE" && find . | LC_ALL=C sort ) > "$WORK/store.after"
check "--runs 단독은 보존 자리를 바꾸지 않는다" "$(diff "$WORK/store.before" "$WORK/store.after")" ""
rm -f "$WORK/trace"
GIT_TRACE="$WORK/trace" suite --runs --round verdict --units U1
check "git 호출 기록은 --round 실행의 호출을 본다" "$([ -s "$WORK/trace" ] && echo 1 || echo 0)" 1

# 7. records that are not whole, and measurements that failed
suite --runs --round whole --units U1,U2
alter "$(record whole U1)" '$d'
suite --runs --round whole --units U1,U2
check "끝 줄이 잘린 레코드만 다시 잰다" "$CALLED" "U1"
check "끝 줄이 잘린 레코드를 다시 잰 뒤 — 종료 0" "$RC" 0
alter "$(record whole U2)" 's/^U2=.*/U2=/'
suite --runs --round whole --units U1,U2
check "셈이 정수가 아닌 레코드만 다시 잰다" "$CALLED" "U2"
printf 'U3\n' > "$FAKE_CTL/fail"
suite --runs --round whole --units U1,U3
check "실패한 측정 — 종료 1" "$RC" 1
check "실패한 측정은 보존하지 않는다" "$(record whole U3)" ""
check "실패한 측정의 단위는 판정하지 않은 것으로 센다" "$(has "$WORK/out" '범위: 판정 1/69 · 새로 잰 단위 없음 · 다시 쓴 단위 U1 ·')" 1
rm -f "$FAKE_CTL/fail"
suite --runs --round whole --units U1,U3
check "실패했던 단위는 다음 실행이 다시 잰다" "$CALLED" "U3"
check "실패했던 단위를 다시 잰 뒤 — 종료 0" "$RC" 0
# A file where the round keeps this input's directory: no record can be written.
d=$(record whole U1); d=${d%/*}
rm -rf "$d"; : > "$d"
suite --runs --round whole --units U1
check "레코드를 쓰지 못하면 — 종료 1" "$RC" 1
check "레코드를 쓰지 못하면 이유를 적는다" "$(has "$WORK/err" 'FAIL: U1 결과 보존 — ')" 1
check "레코드를 쓰지 못해도 잰 셈은 판정한다" "$(has "$WORK/out" 'PASS: U1 셈이 상한 이하다')" 1

# 8. the input moves during a measurement
printf 'echo target\n' > "$TARGET"
printf 'U2\n' > "$FAKE_CTL/touch"
suite --runs --round moved --units U1,U2,U3
check "재는 동안 입력이 바뀌면 — 종료 1" "$RC" 1
check "재는 동안 입력이 바뀌면 다음 단위를 재지 않는다" "$CALLED" "runs-control U1 U2"
check "재는 동안 입력이 바뀌면 까닭을 적는다" "$(has "$WORK/err" 'FAIL: U2 를 재는 동안 측정 입력이 그대로다 — ')" 1
check "재는 동안 입력이 바뀐 단위는 보존하지 않는다" "$(record moved U2)" ""
check "그 앞에 잰 단위는 보존되어 있다" "$([ -n "$(record moved U1)" ] && echo 1 || echo 0)" 1
check "재는 동안 입력이 바뀐 단위는 남은 단위다" "$(has "$WORK/out" '범위: 판정 1/69 · 새로 잰 단위 U1 · 다시 쓴 단위 없음 · 남은 단위 U2,')" 1
rm -f "$FAKE_CTL/touch"

# 10. malformed calls
refused() {
  # refused <label> <argument>...
  local label=$1; shift
  suite "$@"
  check "잘못된 호출은 종료 2 — $label" "$RC" 2
  check "잘못된 호출은 측정 도구를 부르지 않는다 — $label" "$(cat "$FAKE_CTL/calls")" ""
}
n64=$(printf '%064d' 0)
( cd "$STORE" && find . | LC_ALL=C sort ) > "$WORK/store.before"
refused "모르는 단위" --runs --units U99
refused "양성 대조의 이름" --runs --units runs-control
refused "공백으로 이은 목록" --runs --units 'U1 U2'
refused "빈 목록" --runs --units ''
refused "가운데가 빈 목록" --runs --units U1,,U2
refused "끝이 빈 목록" --runs --units U1,
refused "값이 빠진 --units" --runs --units
refused "값 자리에 온 --round" --runs --units --round r1
refused "되풀이한 --units" --runs --units U1 --units U2
refused "빈 회차 이름" --runs --round ''
refused "대문자 회차 이름" --runs --round R1
refused "점으로 시작하는 회차 이름" --runs --round .r1
refused "상위 디렉터리" --runs --round ..
refused "빗금이 든 회차 이름" --runs --round a/b
refused "공백이 든 회차 이름" --runs --round 'a b'
refused "한글 회차 이름" --runs --round 회차
refused "65자 회차 이름" --runs --round "${n64}0"
refused "값이 빠진 --round" --runs --round
refused "값 자리에 온 --units" --runs --round --units U1
refused "되풀이한 --round" --runs --round r1 --round r2
refused "모르는 인자" --runs --unit U3
refused "목록 뒤의 모르는 인자" --runs --units U1 extra
refused "--runs 없이 준 --round" --round r1
refused "--runs 앞에 준 --units" --units U1 --runs
( cd "$STORE" && find . | LC_ALL=C sort ) > "$WORK/store.after"
check "잘못된 호출은 보존 자리를 바꾸지 않는다" "$(diff "$WORK/store.before" "$WORK/store.after")" ""
suite --runs --units U1 --round "$n64"
check "64자 회차 이름과 뒤바꾼 순서는 받는다" "$RC" 0
mkdir -p "$WORK/plain"
cp -R "$R/scripts" "$R/plugins" "$R/tests" "$WORK/plain/"
IN_REPO=$SUITE
SUITE="$WORK/plain/scripts/test-measure-spawn-count.sh"
refused "git 레포 밖의 --round" --runs --round r1
suite --runs --units U1
check "git 레포 밖에서도 --units 만 주면 잰다" "$RC $CALLED" "0 runs-control U1"
SUITE=$IN_REPO

# 11. what is removed
suite --runs --round current --units U1
mkdir -p "$STORE/old" "$STORE/recent" "$STORE/_old" "$WORK/linked"
: > "$STORE/old/kept"
: > "$STORE/oldfile"
ln -s "$WORK/linked" "$STORE/oldlink"
touch -t 202001010000 "$STORE/old" "$STORE/_old" "$STORE/oldfile" "$STORE/current" "$WORK/linked"
suite --runs --round current --units U1
check "오래된 지금 회차의 결과를 쓴다" "$CALLED" ""
check "14일 넘은 회차만 지운다" \
  "$(for d in old recent _old oldfile oldlink current; do [ -e "$STORE/$d" ] && printf '%s ' "$d"; done)" \
  "recent _old oldfile oldlink current "

# 12. other conditions
awk -F '\t' 'BEGIN { OFS = "\t" } $1 == "cond" { if ($2 == "os") $3 = "Elsewhere"; print }' "$FIX/baseline.tsv" > "$FAKE_CTL/cond"
suite --runs --round current
check "다른 호스트 — 종료 0" "$RC" 0
check "다른 호스트 — 판정한 단위가 없다" "$(has "$WORK/out" '범위: 판정 0/69 · 새로 잰 단위 없음 · 다시 쓴 단위 없음 ·')" 1
check "다른 호스트 — 아무것도 재지 않는다" "$CALLED" ""
awk -F '\t' 'BEGIN { OFS = "\t" } $1 == "cond" { if ($2 == "spec") $3 = "0"; print }' "$FIX/baseline.tsv" > "$FAKE_CTL/cond"
suite --runs --units U1
check "낡은 기준선 — 종료 1" "$RC" 1
check "낡은 기준선 — 판정한 단위가 없다" "$(has "$WORK/out" '범위: 판정 0/69')" 1
check "낡은 기준선 — 아무것도 재지 않는다" "$CALLED" ""

printf 'test-measure-spawn-resume: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ] || exit 1
exit 0
