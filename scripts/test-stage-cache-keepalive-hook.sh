#!/usr/bin/env bash
# Test the Stop hook that keeps an implementation lead's prompt cache alive
# while it waits (`plugins/cc-cmds/hooks/stage-cache-keepalive.sh`).
#
# WHAT IT HOLDS THE HOOK TO. Silence and exit 0 wherever it has nothing to keep
# alive; exit 2 with one sentence on stderr when the period passes with a task
# still running; exit 0 as soon as the stage log says a watched task ended,
# before the hook started included, where the last start or completion line of
# each watched task decides and a later start line of the same task means it
# runs again; a cap on wakes in a row, judged after the count has started from 0
# again for a woken turn that started a task that still runs; a mark of the last
# wake that any one turn uses up, and that says nothing when it is not a number;
# one waiter per session; one registration, the last of the `Stop` array. Every
# case gets its own TMPDIR and run directory.
#
# Usage: bash scripts/test-stage-cache-keepalive-hook.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
HOOK="$repo_root/plugins/cc-cmds/hooks/stage-cache-keepalive.sh"
HOOKS_JSON="$repo_root/plugins/cc-cmds/hooks/hooks.json"
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"

# THIS SUITE IS RUN FROM INSIDE PIPELINE STAGES TOO, so every variable the hook
# reads is cleared first and each case sets exactly what it means to.
for v in $(compgen -e); do
  case "$v" in CC_PIPELINE_*|CC_CMDS_CACHE_KEEPALIVE_*) unset "$v" ;; esac
done
unset CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND

d=$(mktemp -d "${TMPDIR:-/tmp}/cc-cache-keepalive-test.XXXXXX")
waiting=""
trap '[ -z "$waiting" ] || kill "$waiting" 2>/dev/null; rm -rf "$d"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

SID='sess/1'
SAFE='sess_1'
STAGE='A#1'

# newcase — a fresh run directory and TMPDIR in $c.
newcase() { c=$(mktemp -d "$d/case.XXXXXX"); mkdir -p "$c/run/log" "$c/run/halt" "$c/tmp"; : > "$c/run/log/$STAGE.json"; }

# input [jq filter] — the Stop input of a lead with one running shell task t1,
# after the filter changed it.
input() {
  jq -cn --arg s "$SID" '{hook_event_name: "Stop", session_id: $s, stop_hook_active: false,
    last_assistant_message: "기다립니다.",
    background_tasks: [{id: "t1", type: "shell", status: "running"}, {id: "old", type: "shell", status: "completed"}]}' \
    | jq -c "${1:-.}"
}

# hook <input> [VAR=value...] — the hook as the lead of an implementation stage
# runs it, with a one-second period unless the case says otherwise.
hook() {
  local in="$1"; shift
  printf '%s' "$in" | env CC_PIPELINE_CACHE_KEEPALIVE=1 CC_PIPELINE_STAGE_ID="$STAGE" \
    CC_PIPELINE_RUN_DIR="$c/run" TMPDIR="$c/tmp" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=1 \
    CC_CMDS_CACHE_KEEPALIVE_POLL_SECS=1 "$@" bash "$HOOK"
}
run() { out=$(hook "$@" 2>"$c/err"); rc=$?; err=$(cat "$c/err"); }
start() {  # start <input> [VAR=value...] — the hook in the background, once it waits
  hook "$@" >"$c/bg.out" 2>"$c/bg.err" & waiting=$!
  wait_until test -s "$c/tmp/cc-cmds-cache-keepalive/$SAFE/waiter"
}
looked() {  # the half line was read: the hook looked at the log, and the log has not changed since
  local m
  m=$(find "$c/tmp" -name '.look.*.tmp' -size +0 2>/dev/null)
  [ -n "$m" ] && [ "$c/run/log/$STAGE.json" -ot "$m" ]
}
finish() { wait "$waiting"; rc=$?; waiting=""; out=$(cat "$c/bg.out"); err=$(cat "$c/bg.err"); }
say() { printf '%s\n' "$1" >> "$c/run/log/$STAGE.json"; }
ends() { cut -f2,3 "$c/run/log/$STAGE.keepalive.tsv" 2>/dev/null | tr '\t\n' ': ' | sed 's/ $//'; }
wakes() { cat "$c/tmp/cc-cmds-cache-keepalive/$SAFE/wakes" 2>/dev/null; }
quiet() {  # quiet <label> — the last run ended 0 with no output and no record
  check "$1" "$rc|$out|$err|$(ends)" "0|||"
}
notice() { printf '{"type":"system","subtype":"task_notification","task_id":"%s","status":"completed"}' "$1"; }
started() { printf '{"type":"system","subtype":"task_started","task_id":"%s","is_backgrounded":true}' "$1"; }

# --- 1 nothing to keep alive --------------------------------------------------
newcase; run "$(input)" CC_PIPELINE_CACHE_KEEPALIVE=
quiet "1 표지가 없으면 조용히 끝난다"
check "1 표지가 없으면 상태 폴더가 생기지 않는다" "$([ -e "$c/tmp/cc-cmds-cache-keepalive" ] && echo yes || echo no)" "no"
newcase; run "$(input)" CC_PIPELINE_STAGE_ID=;             quiet "1 스테이지 id 가 없으면 조용히 끝난다"
newcase; run "$(input)" CC_PIPELINE_RUN_DIR=;              quiet "1 런 디렉터리가 없으면 조용히 끝난다"
newcase; run "$(input '.hook_event_name = "SubagentStop"')"; quiet "1 Stop 이 아니면 조용히 끝난다"
newcase; run "$(input '.agent_id = "agent-7"')";            quiet "1 하위 에이전트면 조용히 끝난다"
newcase; run "$(input '.background_tasks = []')";           quiet "1 백그라운드 작업이 없으면 조용히 끝난다"
newcase; run "$(input 'del(.background_tasks)')";           quiet "1 작업 배열이 없으면 조용히 끝난다"
newcase; run "$(input '.background_tasks |= map(.status = "completed")')"; quiet "1 도는 작업이 없으면 조용히 끝난다"
newcase; run 'this is { not json';                          quiet "1 JSON 이 아닌 입력은 조용히 끝난다"
newcase; : > "$c/run/halt/$STAGE.md"; run "$(input)";       quiet "1 중단 기록이 있으면 조용히 끝난다"
newcase; run "$(input '.last_assistant_message = "끝\n**시험 범위**: 돌린 것"')"; quiet "1 시험 범위 줄이 있는 끝 메시지면 조용히 끝난다"
newcase; run "$(input '.last_assistant_message = "**plan_sha256**: abc"')"; quiet "1 계획 다이제스트 줄이 있는 끝 메시지면 조용히 끝난다"
newcase
nojq="$c/bin"; mkdir -p "$nojq"; ln -s "$(command -v cat)" "$nojq/cat"; bash_bin=$(command -v bash)
in=$(input)
out=$(printf '%s' "$in" | env -i PATH="$nojq" TMPDIR="$c/tmp" CC_PIPELINE_CACHE_KEEPALIVE=1 CC_PIPELINE_STAGE_ID="$STAGE" \
  CC_PIPELINE_RUN_DIR="$c/run" CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 "$bash_bin" "$HOOK" 2>"$c/err"); rc=$?; err=$(cat "$c/err")
quiet "1 jq 가 없으면 조용히 끝난다"

# --- 2 the wake -----------------------------------------------------------------
newcase; run "$(input)"
check "2 도는 shell 작업이 있으면 주기 뒤 2 로 끝난다" "$rc" "2"
check "2 표준 출력은 비어 있다" "$out" ""
check "2 표준 오류는 한 줄이다" "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" "1"
case "$err" in *"call no tool"*"one word"*) ok "2 문면이 도구 없이 한 단어로 답하라고 한다" ;; *) bad "2 문면" "$err" ;; esac
case "$err" in *"handle it now"*"call no tool"*) ok "2 문면이 받은 결과의 처리를 먼저 말한다" ;; *) bad "2 문면의 순서" "$err" ;; esac
check "2 기록에 깨움 1 이 남는다" "$(ends)" "깨움:1"
check "2 기록의 첫 칸은 UTC 시각이다" \
  "$(cut -f1 "$c/run/log/$STAGE.keepalive.tsv" | grep -c -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$')" "1"
check "2 청크·마커·파이프 파일이 남지 않는다" "$(find "$c/tmp" -name '.*.tmp' | wc -l | tr -d ' ')" "0"
newcase; run "$(input '.background_tasks[0].type = "subagent"')"
check "2 도는 subagent 작업이 있어도 2 로 끝난다" "$rc" "2"
newcase; rm -rf "$c/run/log"; run "$(input)"
check "2 기록을 쓸 수 없어도 2 로 끝나고 문면은 그대로다" "$rc|$(printf '%s\n' "$err" | wc -l | tr -d ' ')" "2|1"
newcase; : > "$c/tmp/cc-cmds-cache-keepalive"; run "$(input)"
quiet "2 상태를 쓸 수 없으면 조용히 끝난다"

# --- 3 wakes in a row and the cap ---------------------------------------------
newcase; run "$(input)"; run "$(input '.stop_hook_active = true')"
check "3 이어진 Stop 은 깨움 수를 잇는다" "$(ends)|$(wakes)" "깨움:1 깨움:2|2"
run "$(input '.stop_hook_active = true')" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=2
check "3 상한이면 0 으로 끝나고 상한 줄이 남는다" "$rc|$err|$(ends)" "0||깨움:1 깨움:2 상한:2"
run "$(input)" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=2
check "3 새 턴의 Stop 은 깨움 수를 되돌린다" "$rc|$(wakes)" "2|1"
newcase; run "$(input)" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=0 CC_CMDS_CACHE_KEEPALIVE_POLL_SECS=x
check "3 양의 정수가 아닌 조정값은 기본값으로 읽힌다" "$rc|$(ends)" "2|깨움:1"
again=$(input '.stop_hook_active = true')
again_t2=$(input '.stop_hook_active = true | .background_tasks += [{id: "t2", type: "shell", status: "running"}]')
newcase; run "$(input)"; say "$(started t2)"; run "$again_t2" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=2
check "3 깨운 턴에서 새 작업이 시작돼 돌고 있으면 깨움 수를 되돌린다" "$rc|$(ends)|$(wakes)" "2|깨움:1 깨움:1|1"
run "$again_t2" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=2
check "3 같은 시작 줄로 두 번 되돌리지 않는다" "$rc|$(ends)|$(wakes)" "2|깨움:1 깨움:1 깨움:2|2"
newcase; run "$(input)"; say "$(notice t1)"; say "$(started t1)"; run "$again"
check "3 깨운 턴에서 재개된 작업도 깨움 수를 되돌린다" "$rc|$(ends)|$(wakes)" "2|깨움:1 깨움:1|1"
newcase; run "$(input)"; say "$(started t2)"; say "$(notice t2)"; run "$again"
check "3 깨운 턴에서 시작했다가 끝난 작업은 깨움 수를 되돌리지 않는다" "$rc|$(ends)|$(wakes)" "2|깨움:1 깨움:2|2"
newcase; say "$(started t1)"; run "$(input)"; run "$again"
check "3 깨움 앞의 시작 줄은 깨움 수를 되돌리지 않는다" "$rc|$(ends)|$(wakes)" "2|깨움:1 깨움:2|2"
again_only_t2=$(input '.stop_hook_active = true | .background_tasks = [{id: "t2", type: "shell", status: "running"}]')
newcase; run "$(input)"; say "$(started t2)"; run "$again_t2" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=1
check "3 깨움 수가 상한이어도 깨운 턴에서 새 작업이 시작돼 돌고 있으면 되돌려 다시 깨운다" "$rc|$(ends)|$(wakes)" "2|깨움:1 깨움:1|1"
newcase; run "$(input)"; run "$again" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=1
say "$(started t2)"; run "$again_t2" CC_CMDS_CACHE_KEEPALIVE_MAX_WAKES=1
check "3 상한으로 끝난 턴 뒤의 이어진 Stop 은 앞 깨움의 표지로 되돌리지 않는다" "$rc|$(ends)|$(wakes)" "0|깨움:1 상한:1 상한:1|1"
newcase; run "$(input)"; say "$(notice t1)"; run "$again"
say "$(started t2)"; run "$again_only_t2"
check "3 완료로 끝난 턴 뒤의 이어진 Stop 은 앞 깨움의 표지로 되돌리지 않는다" "$rc|$(ends)|$(wakes)" "2|깨움:1 완료:1 깨움:2|2"
newcase; run "$(input)"; printf 'x\n' > "$c/tmp/cc-cmds-cache-keepalive/$SAFE/mark"; say "$(started t2)"; run "$again_t2"
check "3 숫자가 아닌 표지는 아무것도 말하지 않아 깨움 수를 잇는다" "$rc|$(ends)|$(wakes)" "2|깨움:1 깨움:2|2"

# --- 4 completions in the stage log -------------------------------------------
done_case() {  # done_case <label> <line> — the line ends a long wait with 0
  newcase
  start "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600
  say "$2"
  finish
  check "$1" "$rc|$out|$err|$(ends)" "0|||완료:0"
}
pass_case() {  # pass_case <label> <line> — the line does not end the wait
  newcase
  start "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=3
  say "$2"
  finish
  check "$1" "$rc|$(ends)" "2|깨움:1"
}
done_case "4 지켜보는 작업의 완료 줄이면 0 으로 끝난다" "$(notice t1)"
done_case "4 예약 깨움 턴이 열리는 수명 줄이면 0 으로 끝난다" \
  '{"type":"command_lifecycle","command_uuid":"u1","state":"started","wakeup_source":"loop_wakeup","uuid":"u2","session_id":"s"}'
pass_case "4 예약 깨움 턴이 끝난 수명 줄은 지나친다" \
  '{"type":"command_lifecycle","command_uuid":"u1","state":"completed","uuid":"u3","session_id":"s"}'
pass_case "4 작업 id 가 없는 수명 줄은 started 가 아니면 지나친다" \
  '{"type":"command_lifecycle","command_uuid":"u1","state":"queued","uuid":"u4","session_id":"s"}'
done_case "4 지켜보는 작업의 수명 줄이면 0 으로 끝난다" '{"type":"system","subtype":"command_lifecycle","task_id":"t1"}'
pass_case "4 다른 작업의 완료 줄은 지나친다" "$(notice t2)"
pass_case "4 다른 작업의 수명 줄은 지나친다" '{"type":"command_lifecycle","task_id":"t2"}'
pass_case "4 완료 줄을 인용한 본문은 지나친다" '{"type":"user","message":{"content":"task_notification t1"}}'
pass_case "4 깨진 줄은 지나친다" '{"subtype":"task_notification","task_id":"t1"'
newcase; say "$(notice t1)"; run "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600
check "4 시작 전에 있던 지켜보는 작업의 완료 줄이면 0 으로 끝나고 완료를 남긴다" "$rc|$out|$err|$(ends)" "0|||완료:0"
newcase; say "$(started t1)"; say "$(notice t1)"; run "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600
check "4 시작 전 로그의 마지막 줄이 완료면 0 으로 끝난다" "$rc|$(ends)" "0|완료:0"
newcase; say "$(started t1)"; say "$(notice t1)"; say "$(started t1)"; run "$(input)"
check "4 시작 전 로그에서 완료 뒤에 다시 시작된 작업은 도는 것으로 본다" "$rc|$(ends)" "2|깨움:1"
newcase; say "$(notice t2)"; run "$(input)"
check "4 시작 전에 있던 다른 작업의 완료 줄은 지나친다" "$rc|$(ends)" "2|깨움:1"
both=$(input '.background_tasks += [{id: "t2", type: "shell", status: "running"}]')
newcase; say "$(notice t1)"; say "$(started t2)"; run "$both"
check "4 시작 전 로그에서 지켜보는 두 작업 중 하나의 마지막 줄이 완료면 0 으로 끝난다" "$rc|$(ends)" "0|완료:0"
newcase; say "$(notice t1)"; say "$(started t2)"; say "$(started t1)"; run "$both"
check "4 시작 전 로그에서 지켜보는 두 작업의 마지막 줄이 모두 시작이면 도는 것으로 본다" "$rc|$(ends)" "2|깨움:1"
newcase; say '{"type":"system","subtype":"command_lifecycle","task_id":"t1","state":"started"}'; run "$(input)"
check "4 시작 전에 있던 지켜보는 작업의 started 수명 줄은 지나친다" "$rc|$(ends)" "2|깨움:1"
newcase; say '{"type":"command_lifecycle","command_uuid":"u1","state":"started","uuid":"u2","session_id":"s"}'; run "$(input)"
check "4 시작 전에 있던 예약 깨움의 started 수명 줄은 지나친다" "$rc|$(ends)" "2|깨움:1"
# A completion line being written when the hook starts is read once it is whole.
newcase
line=$(notice t1)
printf '%s\n%s' '{"type":"assistant","message":{"content":"가나다"}}' "${line%??????}" >> "$c/run/log/$STAGE.json"
start "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600
wait_until looked
check "4 시작할 때 쓰는 중이던 완료 줄로는 아직 끝나지 않는다" "$(kill -0 "$waiting" 2>/dev/null && echo 대기 || echo 끝)" "대기"
say "${line#"${line%??????}"}"
finish
check "4 시작할 때 쓰는 중이던 완료 줄도 다 쓰이면 읽는다" "$rc|$(ends)" "0|완료:0"
# A line is read once it is whole, in whatever pieces it was written.
newcase; start "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600
line=$(notice t1)
printf '%s\n%s' '{"type":"assistant","message":{"content":"가나다"}}' "${line%??????}" >> "$c/run/log/$STAGE.json"
wait_until looked
check "4 쓰는 중인 완료 줄로는 끝나지 않는다" "$(kill -0 "$waiting" 2>/dev/null && echo 대기 || echo 끝)" "대기"
say "${line#"${line%??????}"}"
finish
check "4 나뉘어 쓰인 완료 줄도 다 쓰이면 읽는다" "$rc|$(ends)" "0|완료:0"

# The log's time and the marker's may be equal and the line still be new: the
# marker is set to a time of its own here, and the log to the same one. The hook
# waits meanwhile, so the marker is not written again in between.
newcase; start "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600 CC_CMDS_CACHE_KEEPALIVE_POLL_SECS=2
wait_until looked
marker=$(find "$c/tmp" -name '.look.*.tmp')
say "$(notice t1)"
touch -t 203001010000.00 "$c/run/log/$STAGE.json" "$marker"
finish
check "4 마커와 같은 시각에 쓰인 완료 줄도 읽는다" "$rc|$(ends)" "0|완료:0"
newcase; start "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600 CC_CMDS_CACHE_KEEPALIVE_POLL_SECS=2
wait_until looked
rm -f "$(find "$c/tmp" -name '.look.*.tmp')"; say "$(notice t1)"; touch -t 200001010000.00 "$c/run/log/$STAGE.json"
finish
check "4 마커가 없으면 로그를 읽는다" "$rc|$(ends)" "0|완료:0"

# The pause: `sleep` and `mkfifo` are stubs on PATH that note each call.
stubs() {  # stubs <exit of mkfifo, or `real`>
  mkdir -p "$c/bin"
  printf '#!/bin/sh\necho sleep >> "%s/calls"\nexec /bin/sleep "$@"\n' "$c" > "$c/bin/sleep"
  if [ "$1" != real ]; then printf '#!/bin/sh\nexit %s\n' "$1" > "$c/bin/mkfifo"; chmod +x "$c/bin/mkfifo"; fi
  chmod +x "$c/bin/sleep"; : > "$c/calls"
}
newcase; stubs real
run "$(input)" CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 PATH="$c/bin:$PATH" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=2
check "4 멈춤은 sleep 을 띄우지 않는다" "$rc|$(ends)|$(cat "$c/calls")" "2|깨움:1|"
newcase; stubs 1
run "$(input)" CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 PATH="$c/bin:$PATH" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=2
check "4 파이프를 만들 수 없으면 sleep 으로 멈추고 결과는 같다" "$rc|$(ends)|$(sort -u "$c/calls")" "2|깨움:1|sleep"

# --- 5 one waiter per session ---------------------------------------------------
newcase
start "$(input)" CC_CMDS_CACHE_KEEPALIVE_PERIOD_SECS=600
run "$(input)"
second=$rc
finish
check "5 새 대기가 서면 앞 대기는 0 으로 물러난다" "$second|$rc|$err" "2|0|"
check "5 물러난 대기는 교체 줄을 남긴다" "$(ends | tr ' ' '\n' | sort | tr '\n' ' ')" "$(printf '교체:0\n깨움:1\n' | sort | tr '\n' ' ')"

# --- 6 the registration ---------------------------------------------------------
reg() { jq -c "$1" "$HOOKS_JSON" 2>/dev/null; }
mine='select((.command // "") | contains("hooks/stage-cache-keepalive.sh"))'
check "6 모든 이벤트를 통틀어 항목이 정확히 하나" "$(reg "[.hooks[][]?.hooks[]? | $mine] | length")" "1"
check "6 그 항목은 Stop 배열의 마지막이다" "$(reg "[.hooks.Stop[-1].hooks[] | $mine] | length")" "1"
check "6 asyncRewake 이고 timeout 은 600 이다" "$(reg "[.hooks.Stop[-1].hooks[] | $mine | .asyncRewake, .timeout]")" "[true,600]"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
