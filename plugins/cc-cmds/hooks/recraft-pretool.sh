#!/usr/bin/env bash
# recraft PreToolUse hook — holds the Recraft images an unattended visual stage
# generates to the cap the person froze in the interview record.
#
# The gate puts this hook only in the visual stage's settings, under the matcher
# `mcp__recraft__.*`, as
#   bash '<hooks>/recraft-pretool.sh' --run-dir '<run directory>' --cap <n>
# and reads it from stdin as a PreToolUse payload:
#   - `mcp__recraft__get_user` prints nothing and exits 0, which leaves the call
#     to the settings' allow list.
#   - `mcp__recraft__generate_image` counts `tool_input.n` (1 when absent; a
#     value that is not an integer of 1 or more is refused). Holding the lock
#     directory `<run directory>/recraft/usage.lock`, it adds n to the sum of the
#     third column of `<run directory>/recraft/usage.tsv`: over the cap it refuses
#     with a reason that begins `Recraft 상한 도달 — 사용 <sum>장 / 상한 <n>장`,
#     otherwise it appends `<UTC ISO>\t<stage id>\t<n>\t<model or ->` and prints
#     nothing, leaving the call to the allow list. A call that then fails is not
#     taken back: the count is what was asked for.
#   - Every other `mcp__recraft__` tool is refused.
# A missing or malformed argument, an unreadable payload, a usage row whose
# third column is not a positive integer, and a lock it cannot take are refused
# too: every doubt ends on the closed side.
#
# The lock: the hook waits about five seconds for it. When it still cannot take
# it, it removes the lock directory only when that directory is older than two
# minutes (a hook run takes well under a second, so such a lock belongs to a run
# that was cut off) and tries once more; otherwise it refuses with a reason that
# begins `Recraft 상한 훅 잠금 실패`.
#
# A refusal is a `permissionDecision: "deny"` decision on stdout with exit 0;
# without jq it is the reason on stderr with exit 2, which blocks the call too.
#
# Compatibility: bash 3.2 (macOS) — BSD and GNU userland alike.
export LC_ALL=C
unset CDPATH
PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

LOCK=''

deny() {
  local reason=$1
  if command -v jq >/dev/null 2>&1; then
    jq -nc --arg r "$reason" '{
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: $r
      }
    }'
    exit 0
  fi
  printf '%s\n' "$reason" >&2
  exit 2
}

release() {
  [ -n "$LOCK" ] && rmdir "$LOCK" 2>/dev/null
  LOCK=''
  return 0
}

# take_lock <dir> — mkdir the lock, waiting up to about five seconds.
take_lock() {
  local i=0
  while [ "$i" -lt 50 ]; do
    if mkdir "$1" 2>/dev/null; then
      return 0
    fi
    sleep 0.1
    i=$((i + 1))
  done
  return 1
}

rc_main() {
  local run_dir='' cap='' input tool n model stage dir usage sum row third ts
  while [ $# -gt 0 ]; do
    case "$1" in
      --run-dir) [ $# -ge 2 ] || deny "Recraft 상한 훅 인자 오류 — --run-dir 값이 없다"; run_dir=$2; shift 2 ;;
      --cap) [ $# -ge 2 ] || deny "Recraft 상한 훅 인자 오류 — --cap 값이 없다"; cap=$2; shift 2 ;;
      *) deny "Recraft 상한 훅 인자 오류 — 모르는 인자: $1" ;;
    esac
  done
  case "$run_dir" in
    /*) ;;
    *) deny "Recraft 상한 훅 인자 오류 — --run-dir 이 절대 경로가 아니다" ;;
  esac
  [ -d "$run_dir" ] || deny "Recraft 상한 훅 인자 오류 — 런 디렉터리가 없다"
  printf '%s\n' "$cap" | grep -qE '^(0|[1-9][0-9]*)$' \
    || deny "Recraft 상한 훅 인자 오류 — --cap 이 0 이상의 정수가 아니다"
  command -v jq >/dev/null 2>&1 || deny "Recraft 상한 훅 입력 판독 실패 — jq 가 없다"

  input=$(cat) || deny "Recraft 상한 훅 입력 판독 실패 — 표준 입력을 읽지 못했다"
  tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null) \
    || deny "Recraft 상한 훅 입력 판독 실패 — PreToolUse JSON 이 아니다"
  case "$tool" in
    mcp__recraft__get_user) return 0 ;;
    mcp__recraft__generate_image) ;;
    '') deny "Recraft 상한 훅 입력 판독 실패 — tool_name 이 없다" ;;
    *) deny "Recraft 상한 훅 — 이 스테이지가 쓸 수 없는 Recraft 도구다 (${tool})" ;;
  esac

  n=$(printf '%s' "$input" | jq -r '(.tool_input // {}) | if .n == null then "1"
      elif (.n | type) == "number" or (.n | type) == "string" then (.n | tostring)
      else "x" end' 2>/dev/null) \
    || deny "Recraft 상한 훅 입력 판독 실패 — tool_input 을 읽지 못했다"
  printf '%s\n' "$n" | grep -qE '^[1-9][0-9]*$' \
    || deny "Recraft 상한 훅 — n 이 1 이상의 정수가 아니다 (${n})"
  model=$(printf '%s' "$input" | jq -r '(.tool_input // {}).model // empty | tostring' 2>/dev/null) || model=''
  printf '%s\n' "$model" | grep -qE '^[A-Za-z0-9._-]+$' || model='-'
  stage=${CC_PIPELINE_STAGE_ID:-}
  printf '%s\n' "$stage" | grep -qE '^[A-Za-z0-9._#-]+$' || stage='-'

  dir="$run_dir/recraft"
  [ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null || deny "Recraft 상한 훅 — recraft/ 를 만들지 못했다"
  usage="$dir/usage.tsv"
  LOCK="$dir/usage.lock"
  if ! take_lock "$LOCK"; then
    if [ -n "$(find "$LOCK" -maxdepth 0 -type d -mmin +2 2>/dev/null)" ]; then
      rmdir "$LOCK" 2>/dev/null
      take_lock "$LOCK" || { LOCK=''; deny "Recraft 상한 훅 잠금 실패 — 오래된 잠금을 걷은 뒤에도 잡지 못했다"; }
    else
      LOCK=''
      deny "Recraft 상한 훅 잠금 실패 — 다른 호출이 잠금을 잡고 있다"
    fi
  fi
  trap release EXIT

  sum=0
  if [ -e "$usage" ]; then
    [ -f "$usage" ] && [ -r "$usage" ] || deny "Recraft 상한 훅 — 사용 기록을 읽지 못했다"
    while IFS= read -r row || [ -n "$row" ]; do
      [ -n "$row" ] || continue
      third=$(printf '%s\n' "$row" | awk -F '\t' '{ print $3 }')
      printf '%s\n' "$third" | grep -qE '^(0|[1-9][0-9]*)$' \
        || deny "Recraft 상한 훅 — 사용 기록의 행을 읽지 못했다 (${row})"
      sum=$((sum + third))
    done < "$usage"
  fi
  if [ $((sum + n)) -gt "$cap" ]; then
    deny "Recraft 상한 도달 — 사용 ${sum}장 / 상한 ${cap}장 (이번 요청 ${n}장)"
  fi
  ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  printf '%s\t%s\t%s\t%s\n' "$ts" "$stage" "$n" "$model" >> "$usage" \
    || deny "Recraft 상한 훅 — 사용 기록에 쓰지 못했다"
  return 0
}

rc_main "$@"
exit 0
