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
#     holds on every host: for each of the nine target scripts, the exec sites
#     by absolute path and the pipeline elements whose first word is a builtin
#     (neither of which the run count sees) are no more than the baseline's,
#     and every name a target runs through PATH is on the stub list. A name off
#     the list would be a process the run count cannot see.
#   - With `--runs`, the RUN count. It depends on the host, so it is asserted
#     only when the measuring conditions the baseline records equal the present
#     ones. A different `uname -s` or bash version is another host: one line
#     says so and the suite passes with nothing measured. A different digest of
#     the stub list, the unit specs or the fixtures, or a different U8 caller,
#     on the same host, is a baseline that was not regenerated with the change
#     that moved it, and fails. Then: the calibration target counts 6, the
#     builtin pipeline line counts 1 and the function pipeline line counts 2
#     (the omission the tool's head comment states, measured as it states it),
#     every unit counts no more than its bound, no command the trap saw run by
#     name went around its stub, and a unit with a twin counts the same on its
#     small ledgers and on the grown ones.
#
# A BOUND is `tests/fixtures/measure-spawn-count/bounds/<unit>`: one line, the
# unit's largest allowed count, followed by ` no-twin` for a unit measured on
# its small ledgers only. U18's bound is not of U18's count but of U18 less
# U16, the cost of one turn of the supervisor's wait loop. The slices that make
# a unit cheaper lower its bound with the change.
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
# Usage:
#   bash scripts/test-measure-spawn-count.sh          the static count
#   bash scripts/test-measure-spawn-count.sh --runs   the run count

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
MEASURE="$script_dir/measure-spawn-count.sh"
FIX="$repo_root/tests/fixtures/measure-spawn-count"
BASELINE="$FIX/baseline.tsv"
BOUNDS_DIR="$FIX/bounds"
UNITS="U1 U2 U3 U4 U5 U6 U7 U8 U9 U10 U11 U12 U13 U14 U15 U16 U17 U18"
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

MODE=static
case "${1:-}" in
  '') ;;
  --runs) MODE=runs ;;
  *) printf 'usage: test-measure-spawn-count.sh [--runs]\n' >&2; exit 2 ;;
esac

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-measure-spawn-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# field <file> <key> — the value of the first `<key>=` line. The key is compared
# as a string, not a pattern: keys carry repo paths with `/` and `.`.
field() { awk -v k="$2=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' "$1"; }
is_int() { case "$1" in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

finish() {
  printf 'test-measure-spawn-count: %d passed, %d failed\n' "$passed" "$failed"
  [ "$failed" = 0 ] || exit 1
  exit 0
}

[ -f "$MEASURE" ] || { printf 'FAIL: measure-spawn-count.sh not found\n' >&2; exit 2; }
# A missing baseline is a harness defect, not a pass with nothing to compare.
[ -f "$BASELINE" ] || { printf 'FAIL: baseline not found: %s\n' "$BASELINE" >&2; exit 2; }

bash "$MEASURE" --static > "$WORK/static.txt" 2>"$WORK/static.err"
check "정적 셈이 성공한다" "$?" "0"

if [ "$MODE" = static ]; then
# ---------------------------------------------------------------------------
# The static count, on every host.
# ---------------------------------------------------------------------------
rows=$(awk -F '\t' '$1 == "abspath"' "$BASELINE" | wc -l | tr -d ' ')
check "기준선에 절대 경로 실행 행이 아홉 있다" "$rows" "9"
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
check "기준선에 빌트인 파이프라인 요소 행이 아홉 있다" "$rows" "9"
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
# `no-twin` mark after it.
for u in $UNITS; do
  bf="$BOUNDS_DIR/$u"
  if [ -f "$bf" ] && awk 'NR == 1 && ($0 ~ /^[0-9]+$/ || $0 ~ /^[0-9]+ no-twin$/) { ok = 1 } END { exit !(ok && NR == 1) }' "$bf"; then
    ok "$u 의 상한 파일이 정수 하나다"
  else
    bad "$u 의 상한 파일" "$bf 가 없거나 '<정수>' 또는 '<정수> no-twin' 한 줄이 아니다"
  fi
done
finish
fi

# ---------------------------------------------------------------------------
# The measuring conditions. Another host skips every run assertion; a stale
# baseline on this host fails.
# ---------------------------------------------------------------------------
bash "$MEASURE" --cond > "$WORK/cond.now" 2>"$WORK/cond.err"
check "측정 조건을 읽는다" "$?" "0"
awk -F '\t' '$1 == "cond"' "$BASELINE" > "$WORK/cond.base"
check "기준선에 측정 조건 행이 여섯 있다" "$(wc -l < "$WORK/cond.base" | tr -d ' ')" "6"

host=""; stale=""
while IFS="$(printf '\t')" read -r kind key want; do
  now=$(awk -F '\t' -v n="$key" '$2 == n { print $3; exit }' "$WORK/cond.now")
  [ "$now" = "$want" ] && continue
  case "$key" in
    os|bash) host="${host}  ${key}: 기준선 '${want}', 지금 '${now}'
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

for u in $UNITS; do
  bf="$BOUNDS_DIR/$u"
  read -r cap mark < "$bf" 2>/dev/null || cap=""
  if ! is_int "$cap"; then
    bad "$u 상한" "상한 파일 $bf 를 읽지 못했다"
    continue
  fi
  twin=0
  if [ "${mark:-}" != no-twin ] && grep -q "^twin$(printf '\t')" "$FIX/runs/spec/$u"; then twin=1; fi
  if [ "$twin" = 1 ]; then
    bash "$MEASURE" --unit "$u" > "$WORK/$u.out" 2>"$WORK/$u.err"
  else
    bash "$MEASURE" --unit "$u" --small-only > "$WORK/$u.out" 2>"$WORK/$u.err"
  fi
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
