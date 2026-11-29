#!/usr/bin/env bash
# Test driver for plugins/cc-cmds/hooks/recraft-pretool.sh.
#
# Every case runs the hook on a PreToolUse payload against a run directory of
# its own under a temporary directory, so no real run is touched and no network
# is reached. A case passes when the hook prints the deny decision (exit 0) or
# nothing (exit 0), and leaves the usage record as the case expects.
#
# Cases: get_user passes; generate_image with n absent, 1 and 2; n 0, negative,
# a word and a fraction refused; cap 0 refused with no row written; cap 1 lets
# the first call through and refuses the second; a carried-over row counts;
# another recraft tool is refused; no argument, a relative run directory, a bad
# cap and a broken payload are refused; a fresh lock held by someone else ends
# in a lock failure; a stale lock is cleared and the call passes; a broken usage
# row is refused. Every number is checked as a whole value: a multi-line n
# carrying an arithmetic array subscript with a command substitution is refused
# at cap 0 and cap 1 and runs nothing; n of two lines, with a leading zero, of
# seven or twenty digits, in exponent form, or of type boolean, object or array
# is refused; a cap of two lines or ten digits is refused; a usage row whose
# third column has ten or twenty digits is refused; a model or stage id with a
# tab or a newline is written as - on one four-column row.
#
# Compatibility: bash 3.2 (macOS) — BSD and GNU userland alike.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
hook="$repo_root/plugins/cc-cmds/hooks/recraft-pretool.sh"

passed=0
failures=0
ok() { passed=$((passed + 1)); }
bad() { echo "FAIL: $1" >&2; failures=$((failures + 1)); }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

out=''
rc=0
# run_hook <payload> <hook args...> — the hook's stdout lands in $out.
run_hook() {
  local payload=$1
  shift
  out=$(printf '%s' "$payload" | env CC_PIPELINE_STAGE_ID='V#1' bash "$hook" "$@" 2>/dev/null) && rc=0 || rc=$?
}
gen() { # [n json value] [model]
  if [ $# -ge 1 ] && [ -n "$1" ]; then
    jq -nc --argjson n "$1" --arg m "${2:-recraftv4_1_vector}" '{tool_name: "mcp__recraft__generate_image", tool_input: {prompt: "gray square", n: $n, model: $m}}'
  else
    jq -nc '{tool_name: "mcp__recraft__generate_image", tool_input: {prompt: "gray square"}}'
  fi
}
gen_str() { # <n as a JSON string> [model]
  jq -nc --arg n "$1" --arg m "${2:-recraftv4_1_vector}" '{tool_name: "mcp__recraft__generate_image", tool_input: {prompt: "gray square", n: $n, model: $m}}'
}
decision() { printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null; }
reason() { printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null; }
rows() { if [ -f "$1/recraft/usage.tsv" ]; then grep -c . "$1/recraft/usage.tsv" || true; else echo 0; fi; }

expect_pass() { # <name> <run dir> <payload> <hook args...>
  local name=$1
  shift 2
  run_hook "$@"
  if [ "$rc" = 0 ] && [ -z "$out" ]; then ok; else bad "$name — expected no decision, got rc=$rc: $out"; fi
}
expect_deny() { # <name> <reason prefix> <payload> <hook args...>
  local name=$1 prefix=$2
  shift 2
  run_hook "$@"
  if [ "$rc" = 0 ] && [ "$(decision)" = deny ]; then
    case "$(reason)" in
      "$prefix"*) ok ;;
      *) bad "$name — reason does not begin '$prefix': $(reason)" ;;
    esac
  else
    bad "$name — expected a deny decision, got rc=$rc: $out"
  fi
}

# get_user passes and writes nothing.
R1="$T/run1"; mkdir -p "$R1"
expect_pass "get_user" "$R1" '{"tool_name":"mcp__recraft__get_user","tool_input":{}}' --run-dir "$R1" --cap 0
[ ! -e "$R1/recraft/usage.tsv" ] && ok || bad "get_user writes no usage record"

# n absent, 1 and 2 under cap 5: three rows, the third column 1, 1, 2.
R2="$T/run2"; mkdir -p "$R2"
expect_pass "n absent" "$R2" "$(gen)" --run-dir "$R2" --cap 5
expect_pass "n 1" "$R2" "$(gen 1)" --run-dir "$R2" --cap 5
expect_pass "n 2" "$R2" "$(gen 2 recraftv4_1_raster)" --run-dir "$R2" --cap 5
[ "$(awk -F '\t' '{ printf "%s,", $3 }' "$R2/recraft/usage.tsv")" = '1,1,2,' ] && ok \
  || bad "usage third column = $(cat "$R2/recraft/usage.tsv")"
[ "$(awk -F '\t' 'NR == 1 { print $2 "|" $4 } ' "$R2/recraft/usage.tsv")" = 'V#1|-' ] && ok \
  || bad "an absent model is written as - and the stage id is the stage's: $(head -n 1 "$R2/recraft/usage.tsv")"
[ "$(awk -F '\t' 'NR == 3 { print $4 }' "$R2/recraft/usage.tsv")" = recraftv4_1_raster ] && ok \
  || bad "the model column carries the model: $(sed -n 3p "$R2/recraft/usage.tsv")"
[[ "$(head -n 1 "$R2/recraft/usage.tsv")" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'\t' ]] && ok \
  || bad "the first column is a UTC ISO time: $(head -n 1 "$R2/recraft/usage.tsv")"
# The sum 4 plus 2 is over 5.
expect_deny "sum over the cap" "Recraft 상한 도달 — 사용 4장 / 상한 5장" "$(gen 2)" --run-dir "$R2" --cap 5
[ "$(rows "$R2")" = 3 ] && ok || bad "a refused call writes no row"
[ ! -e "$R2/recraft/usage.lock" ] && ok || bad "the lock is released after a run"

# n that is not an integer of 1 or more.
R3="$T/run3"; mkdir -p "$R3"
for v in 0 -1 '"two"' 1.5; do
  expect_deny "n $v" "Recraft 상한 훅 — n 이 1 이상의 정수가 아니다" "$(gen "$v")" --run-dir "$R3" --cap 5
done
[ "$(rows "$R3")" = 0 ] && ok || bad "refused n writes no row"

# n as a whole value: an arithmetic array subscript with a command substitution
# on the first line and an integer on the second is refused before any
# arithmetic, at cap 0 and at cap 1, and the command never runs.
for c in 0 1; do
  RI="$T/runi$c"; mkdir -p "$RI"
  inj=$(printf 'a[$(touch %s)0]+\n1' "$T/pwned$c")
  expect_deny "injected n at cap $c" "Recraft 상한 훅 — n 이 1 이상의 정수가 아니다" "$(gen_str "$inj")" --run-dir "$RI" --cap "$c"
  [ ! -e "$T/pwned$c" ] && ok || bad "the hook ran a command taken from n at cap $c"
  [ "$(rows "$RI")" = 0 ] && ok || bad "an injected n writes no row at cap $c"
done
for v in "$(printf '1\n1')" 007 1234567 99999999999999999999 9223372036854775808 ' 1' '1 '; do
  expect_deny "n string [$v]" "Recraft 상한 훅 — n 이 1 이상의 정수가 아니다" "$(gen_str "$v")" --run-dir "$R3" --cap 9
done
for v in true '{}' '[1]' 1e30; do
  expect_deny "n $v" "Recraft 상한 훅 — n 이 1 이상의 정수가 아니다" "$(gen "$v")" --run-dir "$R3" --cap 9
done
[ "$(rows "$R3")" = 0 ] && ok || bad "a refused whole-value n writes no row"
# A numeric string of six digits and the JSON null (read as absent) pass.
RS="$T/runs"; mkdir -p "$RS"
expect_pass "n string 3" "$RS" "$(gen_str 3)" --run-dir "$RS" --cap 999999
expect_pass "n null" "$RS" "$(gen null)" --run-dir "$RS" --cap 999999
expect_pass "n string of six digits" "$RS" "$(gen_str 999995)" --run-dir "$RS" --cap 999999
[ "$(awk -F '\t' '{ printf "%s,", $3 }' "$RS/recraft/usage.tsv")" = '3,1,999995,' ] && ok \
  || bad "whole-value n rows = $(cat "$RS/recraft/usage.tsv")"

# A cap of two lines or ten digits is refused.
expect_deny "cap of two lines" "Recraft 상한 훅 인자 오류" "$(gen 1)" --run-dir "$R3" --cap "$(printf '1\n1')"
expect_deny "cap of ten digits" "Recraft 상한 훅 인자 오류" "$(gen 1)" --run-dir "$R3" --cap 1234567890
expect_deny "cap with a leading zero" "Recraft 상한 훅 인자 오류" "$(gen 1)" --run-dir "$R3" --cap 05

# A usage row whose third column is too long to add safely is refused.
for v in 1234567890 99999999999999999999; do
  RL="$T/runl$v"; mkdir -p "$RL/recraft"
  printf '2026-11-27T00:00:00Z\t이월\t%s\t-\n' "$v" > "$RL/recraft/usage.tsv"
  expect_deny "usage third column $v" "Recraft 상한 훅 — 사용 기록의 행을 읽지 못했다" "$(gen 1)" --run-dir "$RL" --cap 9
done

# A model or stage id carrying a tab or a newline is written as - on one row.
RM="$T/runm"; mkdir -p "$RM"
expect_pass "model with a tab and a newline" "$RM" "$(gen 1 "$(printf 'a\tb\nc')")" --run-dir "$RM" --cap 5
[ "$(rows "$RM")" = 1 ] && [ "$(awk -F '\t' '{ print NF "|" $4 }' "$RM/recraft/usage.tsv")" = '4|-' ] && ok \
  || bad "a model with a tab and a newline is written as -: $(cat "$RM/recraft/usage.tsv")"
out=$(gen 1 | env CC_PIPELINE_STAGE_ID="$(printf 'V#1\nx')" bash "$hook" --run-dir "$RM" --cap 5 2>/dev/null) && rc=0 || rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] && [ "$(rows "$RM")" = 2 ] \
  && [ "$(awk -F '\t' 'NR == 2 { print NF "|" $2 }' "$RM/recraft/usage.tsv")" = '4|-' ] && ok \
  || bad "a stage id with a newline is written as -: rc=$rc $(cat "$RM/recraft/usage.tsv")"

# Cap 0: refused, no row.
R4="$T/run4"; mkdir -p "$R4"
expect_deny "cap 0" "Recraft 상한 도달 — 사용 0장 / 상한 0장" "$(gen 1)" --run-dir "$R4" --cap 0
[ "$(rows "$R4")" = 0 ] && ok || bad "cap 0 writes no row"

# Cap 1: the first call passes, the second is refused.
R5="$T/run5"; mkdir -p "$R5"
expect_pass "cap 1 first" "$R5" "$(gen 1)" --run-dir "$R5" --cap 1
expect_deny "cap 1 second" "Recraft 상한 도달 — 사용 1장 / 상한 1장" "$(gen 1)" --run-dir "$R5" --cap 1
[ "$(rows "$R5")" = 1 ] && ok || bad "cap 1 leaves one row"

# A carried-over row counts.
R6="$T/run6"; mkdir -p "$R6/recraft"
printf '2026-11-27T00:00:00Z\t이월\t3\t-\n' > "$R6/recraft/usage.tsv"
expect_deny "carried-over sum" "Recraft 상한 도달 — 사용 3장 / 상한 3장" "$(gen 1)" --run-dir "$R6" --cap 3
expect_pass "carried-over sum under the cap" "$R6" "$(gen 1)" --run-dir "$R6" --cap 4

# A broken usage row is refused.
R7="$T/run7"; mkdir -p "$R7/recraft"
printf 'garbage\n' > "$R7/recraft/usage.tsv"
expect_deny "broken usage row" "Recraft 상한 훅 — 사용 기록의 행을 읽지 못했다" "$(gen 1)" --run-dir "$R7" --cap 9

# Another recraft tool, and every malformed input.
expect_deny "another recraft tool" "Recraft 상한 훅 — 이 스테이지가 쓸 수 없는 Recraft 도구다" \
  '{"tool_name":"mcp__recraft__vectorize_image","tool_input":{}}' --run-dir "$R3" --cap 5
expect_deny "no argument" "Recraft 상한 훅 인자 오류" "$(gen 1)"
expect_deny "relative run directory" "Recraft 상한 훅 인자 오류" "$(gen 1)" --run-dir run3 --cap 5
expect_deny "missing run directory" "Recraft 상한 훅 인자 오류" "$(gen 1)" --run-dir "$T/gone" --cap 5
expect_deny "bad cap" "Recraft 상한 훅 인자 오류" "$(gen 1)" --run-dir "$R3" --cap -1
expect_deny "unknown argument" "Recraft 상한 훅 인자 오류" "$(gen 1)" --run-dir "$R3" --cap 1 --extra
expect_deny "broken payload" "Recraft 상한 훅 입력 판독 실패" 'not json' --run-dir "$R3" --cap 5
expect_deny "payload with no tool name" "Recraft 상한 훅 입력 판독 실패" '{}' --run-dir "$R3" --cap 5

# A fresh lock someone else holds ends in a lock failure and writes no row.
R8="$T/run8"; mkdir -p "$R8/recraft/usage.lock"
expect_deny "fresh held lock" "Recraft 상한 훅 잠금 실패" "$(gen 1)" --run-dir "$R8" --cap 5
[ -d "$R8/recraft/usage.lock" ] && [ "$(rows "$R8")" = 0 ] && ok || bad "a fresh lock is left in place and no row is written"

# A stale lock (older than two minutes) is cleared and the call passes.
R9="$T/run9"; mkdir -p "$R9/recraft/usage.lock"
touch -t 202001010000 "$R9/recraft/usage.lock"
expect_pass "stale lock" "$R9" "$(gen 1)" --run-dir "$R9" --cap 5
[ "$(rows "$R9")" = 1 ] && [ ! -e "$R9/recraft/usage.lock" ] && ok || bad "a stale lock is cleared, one row written, lock released"

[ -x "$hook" ] && ok || bad "hook file is not executable: $hook"

echo "recraft-pretool-hook: $passed passed, $failures failed"
[ "$failures" -eq 0 ]
