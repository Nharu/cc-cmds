#!/usr/bin/env bash
# Test the PreToolUse hook that refuses a long foreground Bash call of an
# implementation or lead-fix stage's lead
# (`plugins/cc-cmds/hooks/stage-foreground-wait-pretool.sh`).
#
# WHAT IT HOLDS THE HOOK TO. A deny whenever a foreground call declares a
# `timeout` above 180000 ms, whatever the command is; silence and exit 0 for
# every other call and wherever the stage marker is missing; a reason that says
# to run in the background, end the turn and drop the timeout; one
# registration, under the `PreToolUse` Bash matcher.
#
# Usage: bash scripts/test-stage-foreground-wait-pretool-hook.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
HOOK="$repo_root/plugins/cc-cmds/hooks/stage-foreground-wait-pretool.sh"
HOOKS_JSON="$repo_root/plugins/cc-cmds/hooks/hooks.json"

# THIS SUITE IS RUN FROM INSIDE PIPELINE STAGES TOO, so every variable the hook
# reads is cleared first and each case sets exactly what it means to.
for v in $(compgen -e); do
  case "$v" in CC_PIPELINE_*) unset "$v" ;; esac
done
unset CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND

d=$(mktemp -d "${TMPDIR:-/tmp}/cc-foreground-wait-test.XXXXXX")
trap 'rm -rf "$d"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

GATE='/run/plugin/cc-cmds/orchestrator/gate.sh'

# input <command> [jq filter] — the PreToolUse input of a lead's foreground Bash
# call with timeout 600000, after the filter changed it.
input() {
  jq -cn --arg c "$1" '{hook_event_name: "PreToolUse", session_id: "s", tool_name: "Bash",
    tool_input: {command: $c, timeout: 600000}}' | jq -c "${2:-.}"
}

# run <input> [VAR=value...] — the hook as the lead of an implementation stage runs it.
run() {
  local in="$1"; shift
  out=$(printf '%s' "$in" | env CC_PIPELINE_CACHE_KEEPALIVE=1 "$@" bash "$HOOK" 2>"$d/err"); rc=$?
  err=$(cat "$d/err")
}
decision() { printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null; }
reason() { printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null; }
denied() {  # denied <label> — the last run ended 0 with a deny on stdout only
  check "$1" "$rc|$(decision)|$err" "0|deny|"
}
quiet() {  # quiet <label> — the last run ended 0 with no output
  check "$1" "$rc|$out|$err" "0||"
}

# --- 1 long foreground calls are denied, whatever the command --------------------
run "$(input 'sleep 580')";                       denied "1 timeout 600000 인 sleep 580 은 거부된다"
run "$(input 'caffeinate -i -t 600')";            denied "1 caffeinate 는 거부된다"
printf 'sleep 590\n' > "$d/wait.sh"
run "$(input "bash $d/wait.sh")";                 denied "1 임시 대기 스크립트는 거부된다"
run "$(input 'while ! test -f done; do sleep 5; done')"; denied "1 while 반복문은 거부된다"
run "$(input 'make check-push CHECK_PUSH_SECTIONS=67d')"; denied "1 시험과 빌드는 거부된다"
run "$(input "$GATE exec --manifest m --target t --segment S1 --cutpoint 커밋 --surface 읽기 -- sleep 580")"
denied "1 게이트로 감싼 같은 명령도 거부된다"
run "$(input 'sleep 1' '.tool_input.timeout = 180001')"; denied "1 180001 은 거부된다"
run "$(input 'sleep 1' '.tool_input.run_in_background = false')"; denied "1 run_in_background false 는 거부된다"
run "$(input 'sleep 1' '.tool_input.timeout = "600000"')"; denied "1 숫자 문자열 timeout 도 읽힌다"
check "1 표준 출력은 JSON 한 줄이다" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')|$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName')" "1|PreToolUse"

# --- 2 the reason ----------------------------------------------------------------
run "$(input 'sleep 580')"
r=$(reason)
case "$r" in "[cc-foreground-wait] "*) ok "2 사유는 표지로 시작한다" ;; *) bad "2 사유의 표지" "$r" ;; esac
case "$r" in *"run_in_background: true"*) ok "2 사유가 백그라운드 실행을 말한다" ;; *) bad "2 백그라운드" "$r" ;; esac
case "$r" in *"end the turn"*) ok "2 사유가 턴을 끝내라고 한다" ;; *) bad "2 턴 끝내기" "$r" ;; esac
case "$r" in *"without timeout"*) ok "2 사유가 timeout 을 빼라고 한다" ;; *) bad "2 timeout 빼기" "$r" ;; esac
case "$r" in *"hold the turn for 600s"*) ok "2 초 자리가 600 으로 채워진다" ;; *) bad "2 초 자리" "$r" ;; esac
run "$(input 'sleep 1' '.tool_input.timeout = 180001')"
case "$(reason)" in *"hold the turn for 180s"*) ok "2 초 자리는 내림으로 채워진다" ;; *) bad "2 초 내림" "$(reason)" ;; esac

# --- 3 everything else passes in silence ------------------------------------------
run "$(input 'sleep 580')" CC_PIPELINE_CACHE_KEEPALIVE=;    quiet "3 표지가 없으면 통과한다"
run "$(input 'sleep 580')" CC_PIPELINE_CACHE_KEEPALIVE=0;   quiet "3 표지가 1 이 아니면 통과한다"
run "$(input 'sleep 1' 'del(.tool_input.timeout)')";         quiet "3 timeout 이 없으면 통과한다"
run "$(input 'sleep 1' '.tool_input.timeout = 180000')";     quiet "3 180000 은 통과한다"
run "$(input 'sleep 580' '.tool_input.run_in_background = true')"; quiet "3 백그라운드는 통과한다"
run "$(input 'sleep 580' '.agent_id = "agent-7"')";          quiet "3 하위 에이전트는 통과한다"
run "$(input 'sleep 1' '.tool_input.timeout = "ten minutes"')"; quiet "3 숫자가 아닌 timeout 은 통과한다"
run "$(input 'sleep 1' '.tool_input.timeout = null')";       quiet "3 null timeout 은 통과한다"
run "$(input 'sleep 1' '.tool_input.timeout = -1')";         quiet "3 음수 timeout 은 통과한다"
run 'this is { not json';                                    quiet "3 깨진 입력은 통과한다"
run '[1,2]';                                                 quiet "3 객체가 아닌 JSON 은 통과한다"
nojq="$d/bin"; mkdir -p "$nojq"; ln -s "$(command -v cat)" "$nojq/cat"; bash_bin=$(command -v bash)
in=$(input 'sleep 580')
out=$(printf '%s' "$in" | env -i PATH="$nojq" CC_PIPELINE_CACHE_KEEPALIVE=1 CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 \
  "$bash_bin" "$HOOK" 2>"$d/err"); rc=$?; err=$(cat "$d/err")
quiet "3 jq 가 없으면 통과한다"

# --- 4 the registration -------------------------------------------------------------
reg() { jq -c "$1" "$HOOKS_JSON" 2>/dev/null; }
mine='select((.command // "") | contains("hooks/stage-foreground-wait-pretool.sh"))'
check "4 모든 이벤트를 통틀어 항목이 정확히 하나" "$(reg "[.hooks[][]?.hooks[]? | $mine] | length")" "1"
check "4 그 항목은 PreToolUse 의 Bash matcher 아래에 있고 timeout 은 5 다" \
  "$(reg "[.hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[] | $mine | .timeout]")" "[5]"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
