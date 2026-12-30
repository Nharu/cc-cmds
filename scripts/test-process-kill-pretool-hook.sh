#!/usr/bin/env bash
# Test the PreToolUse hook that refuses a Bash call ending processes by name
# when its options are misplaced or it would reach processes of others
# (`plugins/cc-cmds/hooks/process-kill-pretool.sh`, which splits commands with
# `plugins/cc-cmds/hostq/classify.sh`).
#
# WHAT IT HOLDS THE HOOK TO. A deny with the reordered command for an option
# after the first pattern, whether or not the lookup works; a deny naming the
# kind of each protected match (an unattended run, a Claude process, another
# session, a launchd agent); silence and exit 0 for this session's own
# processes, for processes nobody can be told to own, for a `kill` with written
# pids and for whatever the hook cannot judge; no credential or command line of
# another process in a reason; one registration, under the `PreToolUse` Bash
# matcher.
#
# NO PROCESS IS SIGNALLED. The hook only gets JSON. `pgrep`, `ps`, `launchctl`
# and `uname` are stubs printing fixed tables, and the `pkill` and `killall`
# stubs record a call; the last section asserts that nothing was recorded.
#
# Usage: bash scripts/test-process-kill-pretool-hook.sh

# shellcheck disable=SC2016  # the commands under test hold literal `$`
set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
HOOK="$repo_root/plugins/cc-cmds/hooks/process-kill-pretool.sh"
HOOKS_JSON="$repo_root/plugins/cc-cmds/hooks/hooks.json"

# THIS SUITE IS RUN FROM INSIDE PIPELINE STAGES TOO, so every variable the hook
# reads is cleared first and each case sets exactly what it means to.
for v in $(compgen -e); do
  case "$v" in CC_PIPELINE_*) unset "$v" ;; esac
done
unset CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND CC_CMDS_PROCESS_KILL_PROC_ROOT CLAUDE_CODE_SESSION_ID

d=$(mktemp -d "${TMPDIR:-/tmp}/cc-process-kill-test.XXXXXX")
trap 'rm -rf "$d"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# --- the stubs ----------------------------------------------------------------------
stub="$d/stub"; mkdir -p "$stub" "$d/work"
mk() { { printf '#!/bin/bash\n'; cat; } > "$stub/$1"; chmod +x "$stub/$1"; }
mk uname <<'EOF'
echo "${ST_OS:-Darwin}"
EOF
# Records its words, one `<…>` each, and prints the pids the case set. Like the
# real one it ends 2 on a signal, on an option only `pkill` has and on `-f` alone.
mk pgrep <<'EOF'
{ for a in "$@"; do printf '<%s>' "$a"; done; printf ' in %s\n' "$(pwd -P)"; } >> "$ST_DIR/pgrep.log"
[ -z "${ST_PGREP_RC:-}" ] || exit "$ST_PGREP_RC"
[ "$*" != -f ] || exit 2
for a in "$@"; do
  case "$a" in --) break ;; -[0-9]*|-m|-S|-SEGV|-KILL|-kill|-TRAP|-RTMIN*) exit 2 ;; esac
done
[ -n "${ST_PIDS:-}" ] || exit 1
for p in $ST_PIDS; do echo "$p"; done
EOF
mk ps <<'EOF'
echo "$*" >> "$ST_DIR/ps.log"
case " $* " in *" -E"*) cat "$ST_DIR/env"; exit 0 ;; esac
read -r hook < "$ST_DIR/hookpid"
while IFS= read -r l; do l=${l/@HOOK@/$hook}; printf '%s\n' "${l/@SHELL@//bin/bash}"; done < "$ST_DIR/table"
EOF
mk launchctl <<'EOF'
echo "$*" >> "$ST_DIR/launchctl.log"
cat "$ST_DIR/labels"
EOF
for t in pkill killall; do
  mk "$t" <<'EOF'
echo "$0 $*" >> "$ST_DIR/killed.log"
EOF
done

# The process table: 200 is the Claude process this hook runs under, 300 another
# session's, 400 the supervisor of an unattended run. `@SHELL@` stands for
# `/bin/bash`: `scripts/test-meta-invariants.sh` reads a line spelling `bash`
# before a pipeline script as a suite that runs it, and this one runs none.
cat > "$d/table" <<'EOF'
    1     0 /sbin/launchd
  100     1 /Applications/iTerm.app/Contents/MacOS/iTerm2
  200   100 claude --resume
  210   200 /bin/zsh -c eval
@HOOK@   210 bash process-kill-pretool.sh
  220   210 python3 -m http.server 8080
  230     1 /opt/py/bin/python3 -m http.server 8080 --nohup
  240   200 @SHELL@ /p/orchestrator/gate.sh exec --manifest m -- python3 -m http.server 8080
  241   240 python3 -m http.server 8080
  300   100 /Users/x/.local/bin/claude
  310   300 /bin/zsh -c eval
  320   310 /bin/cat --token hunter2-cmdline
  330     1 /opt/node/bin/node server.js
  340     1 /opt/node/bin/node worker.js
  350     1 /Users/x/Library/Application Support/Claude/claude-code/2.1/claude.app/Contents/MacOS/claude --print
  360     1 node /opt/lib/node_modules/@anthropic-ai/claude-code/cli.js
  370   100 /Applications/Claude.app/Contents/MacOS/Claude
  400     1 @SHELL@ /p/orchestrator/gate.sh supervise-stage --manifest m
  410     1 @SHELL@ /r/orchestrator/test-run.sh
  420     1 @SHELL@ -euo pipefail /p/orchestrator/run.sh --manifest m
  430     1 @SHELL@ -oe pipefail /p/orchestrator/run.sh --manifest m
  440     1 @SHELL@ -norc /p/orchestrator/run.sh --manifest m
  450     1 @SHELL@ -euo pipefail -c /p/orchestrator/run.sh
  500     1 /opt/agent/bin/agentd
  510   500 /bin/sleep 5
  600     1 /Applications/Safari.app/Contents/MacOS/Safari
  610     1 /bin/sleep 77
  620     1 /bin/sleep 78
EOF
cat > "$d/env" <<'EOF'
  230 /opt/py/bin/python3 -m http.server 8080 --nohup PATH=/bin CLAUDE_CODE_SESSION_ID=sess-me API_KEY=hunter2-env
  330 /opt/node/bin/node server.js CLAUDE_CODE_SESSION_ID=sess-other API_KEY=hunter2-env HOME=/x
  340 /opt/node/bin/node worker.js CC_PIPELINE_RUN_ID=run-9 API_KEY=hunter2-env CLAUDE_CODE_SESSION_ID=sess-run
  610 /bin/sleep 77
EOF
printf 'PID\tStatus\tLabel\n500\t0\tcom.example.agent\n600\t0\tapplication.com.apple.Safari.1.2\n-\t0\tcom.example.idle\n' > "$d/labels"

GATE='/p/orchestrator/gate.sh exec --manifest m --target t --cutpoint 커밋 --surface 읽기 --'

# input <command> [jq filter] — the PreToolUse input of a Bash call.
input() {
  jq -cn --arg c "$1" --arg d "$d/work" '{hook_event_name: "PreToolUse", session_id: "sess-me",
    cwd: $d, tool_name: "Bash", tool_input: {command: $c}}' | jq -c "${2:-.}"
}
# run <input> [VAR=value...] — the hook with the stubs in front. Its pid is
# written down first, so the table can put it under its session.
run() {
  local in="$1"; shift
  : > "$d/pgrep.log"; : > "$d/ps.log"; : > "$d/launchctl.log"
  out=$(printf '%s' "$in" | env PATH="$stub:$PATH" ST_DIR="$d" USER=ian CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 "$@" \
    bash -c 'echo $$ > "$1"; exec bash "$2"' _ "$d/hookpid" "$HOOK" 2>"$d/err"); rc=$?
  err=$(cat "$d/err")
}
# cmd <command> [VAR=value...]
cmd() { local c="$1"; shift; run "$(input "$c")" "$@"; }
decision() { printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null; }
reason() { printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null; }
denied() {  # denied <label> — the last run ended 0 with a deny on stdout only
  check "$1" "$rc|$(decision)|$err" "0|deny|"
}
quiet() {  # quiet <label> — the last run ended 0 with no output
  check "$1" "$rc|$out|$err" "0||"
}
says() {  # says <label> <text> — the last reason holds the text
  case "$(reason)" in *"$2"*) ok "$1" ;; *) bad "$1" "'$2' 가 없다: $(reason)" ;; esac
}
lacks() {  # lacks <label> <text> — there is a reason and it does not hold the text
  case "$(reason)" in '') bad "$1" "이유문이 비었다" ;; *"$2"*) bad "$1" "'$2' 가 있다: $(reason)" ;; *) ok "$1" ;; esac
}
asked() { check "$1" "$(sed 's/ in .*//' "$d/pgrep.log")" "$2"; }  # asked <label> <the pgrep words>
unasked() { check "$1" "$(cat "$d/pgrep.log" "$d/ps.log")" ""; }  # unasked <label> — nothing was looked up

# --- 1 misplaced options -------------------------------------------------------------
INCIDENT='pkill -f "http.server .*--bind 127.0.0.1" -u $USER -n'
FIXED="pkill -u \"\$USER\" -n -f 'http.server .*--bind 127.0.0.1'"
cmd "$INCIDENT";                               denied "1 사고 명령은 거부된다"
says "1 사고 명령의 고친 꼴을 알려 준다" "$FIXED"
case "$(reason)" in "[cc-process-kill] "*) ok "1 사유는 표지로 시작한다" ;; *) bad "1 사유의 표지" "$(reason)" ;; esac
check "1 표준 출력은 JSON 한 줄이다" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')|$(printf '%s' "$out" | jq -r '.hookSpecificOutput.hookEventName')" "1|PreToolUse"
asked "1 조회는 고친 순서로 한다" '<-u><ian><-n><-f><--><http.server .*--bind 127.0.0.1>'
cmd "$INCIDENT" ST_PGREP_RC=3;                 denied "1 조회가 실패해도 사고 명령은 거부된다"
says "1 조회가 실패하면 순서를 고친 명령을 알려 준다" "$FIXED"
cmd "$GATE $INCIDENT" CC_PIPELINE_RUN_ID=run-1; denied "1 게이트로 감싼 사고 명령도 스테이지에서 거부된다"
says "1 감싼 명령은 -- 뒤만 바꾸라고 한다" '`--` 뒤만'
cmd "$INCIDENT" ST_OS=Linux;                   denied "1 Linux 에서도 거부된다"
run "$(input "$INCIDENT" '.agent_id = "agent-7"')"; denied "1 하위 에이전트의 호출도 거부된다"
cmd 'pkill -f foo -9';                         denied "1 패턴 뒤의 신호는 거부된다"
says "1 뒤에 온 신호를 앞으로 옮긴다" 'pkill -9 -f foo'
cmd 'pkill -f -- foo -n';                      denied "1 -- 가 앞에 있어도 거부된다"
says "1 -- 는 패턴 앞에 남는다" 'pkill -n -f -- foo'
cmd 'pkill -0 foo -n';                         denied "1 신호 0 도 거부된다"
cmd 'killall python3 -u ian';                  denied "1 killall 의 이름 뒤 옵션은 거부된다"
says "1 killall 의 고친 꼴" 'killall -u ian python3'
cmd 'kill $(pgrep -f foo -u ian)';             denied "1 kill 에 넘기는 pgrep 도 거부된다"
says "1 pgrep 의 고친 꼴" 'pgrep -u ian -f foo'
cmd 'kill -9 `pgrep -f foo -u ian`';           denied "1 백틱으로 넘겨도 거부된다"
cmd 'kill "$(pgrep -f "a b" -u x)"';           denied "1 큰따옴표 안의 치환도 읽는다"
cmd 'pgrep -f foo -u ian | grep -v 1 | xargs kill -9'; denied "1 xargs kill 로 가는 pgrep 은 거부된다"
cmd 'for p in $(pgrep -f foo -u ian); do kill "$p"; done'; denied "1 for 로 도는 pgrep 은 거부된다"
cmd 'P=$(pgrep -f foo -u ian); kill $P';       denied "1 변수로 넘기는 pgrep 은 거부된다"
cmd 'p=($(pgrep -f foo -u ian)); kill "${p[@]}"'; denied "1 배열로 넘기는 pgrep 은 거부된다"
cmd 'pgrep -f foo -u ian | while read -r p; do kill "$p"; done'; denied "1 while read 로 넘기는 pgrep 은 거부된다"
cmd "bash -c 'pkill -f foo -n'";               denied "1 bash -c 문자열도 읽는다"
for c in 'bash -euo pipefail -c' 'bash -eo pipefail -c' 'bash -eu -o pipefail -c' 'bash -co pipefail' \
  'bash -oc pipefail' 'bash -c -e' 'bash -c --' 'bash -eO extglob -c' 'bash +O extglob -c' \
  'bash --rcfile /dev/null -c' 'bash -norc -noprofile -c' 'sh -euo pipefail -c' 'zsh -euo pipefail -c' \
  'zsh -oerrexit -c' 'zsh --emulate sh -c'; do
  cmd "$c 'pkill -f foo -n'";                  denied "1 셸 옵션 뒤의 문자열도 읽는다: $c"
done
cmd "bash -euo pipefail run.sh -c 'pkill -f foo -n'"; quiet "1 스크립트에 넘기는 -c 는 문자열이 아니다"
cmd 'x=$(pkill -f foo -n)';                    denied "1 치환 안의 pkill 도 읽는다"
cmd 'cd /x && sudo -u root /usr/bin/pkill -f foo -n'; denied "1 sudo 와 경로가 붙어도 읽는다"
cmd 'pkill -fu ian foo -n';                    denied "1 묶은 옵션 뒤의 패턴 다음 옵션은 거부된다"
cmd 'pkill -fu ian foo';                       quiet "1 묶은 옵션의 값은 패턴이 아니다"
asked "1 묶은 옵션은 값과 함께 조회한다" '<-f><-u><ian><--><foo>'
cmd 'killall -s foo -u ian';                   denied "1 macOS 의 killall -s 는 값이 없다"
cmd 'killall -s TERM foo' ST_OS=Linux;         quiet "1 Linux 의 killall -s 는 값을 받는다"
asked "1 Linux 의 신호 이름은 이름이 아니다" '<-x><--><foo>'

# --- 2 whose process it is --------------------------------------------------------------
cmd "pkill -f 'http.server 8080'" ST_PIDS='220 230'; quiet "2 자기 세션의 서버만 걸리면 통과한다"
asked "2 조회는 같은 인자의 pgrep 이다" '<-f><--><http.server 8080>'
check "2 조회는 입력의 cwd 에서 한다" "$(sed 's/.* in //' "$d/pgrep.log")" "$(cd "$d/work" && pwd -P)"
cmd "$GATE pkill -f 'http.server 8080'" ST_PIDS='240 241' CC_PIPELINE_RUN_ID=run-1
quiet "2 게이트로 띄운 자기 서버와 그 래퍼는 통과한다"
cmd 'pkill -f sleep' ST_PIDS='610 620';        quiet "2 주인을 모르는 프로세스만 걸리면 통과한다"
cmd 'pkill Safari' ST_PIDS=600;                quiet "2 화면에서 연 앱은 통과한다"
cmd 'pkill -f test-run' ST_PIDS=410;           quiet "2 test- 스크립트는 런 감독자가 아니다"
cmd 'pkill -f run.sh' ST_PIDS=450;             quiet "2 -c 문자열에 적힌 경로는 런 감독자가 아니다"
cmd 'pkill -f foo';                            quiet "2 걸리는 것이 없으면 통과한다"

kind() {  # kind <label> <pid> <kind text>
  cmd 'pkill -f foo' ST_PIDS="610 $2"
  denied "2 섞이면 거부된다: $1"
  says "2 종류와 pid 를 적는다: $1" "$3"
}
kind "Claude 프로세스" 300 '다른 Claude 세션 pid 300 (claude)'
kind "데스크톱 앱의 claude" 350 '다른 Claude 세션 pid 350 (claude)'
kind "npm 으로 설치한 claude" 360 '다른 Claude 세션 pid 360 (node)'
kind "Claude 앱" 370 '다른 Claude 세션 pid 370 (Claude)'
kind "런 감독자" 400 '무인 런 pid 400 (bash)'
kind "옵션을 붙여 띄운 런 감독자" 420 '무인 런 pid 420 (bash)'
kind "묶음 앞쪽의 -o 로 띄운 런 감독자" 430 '무인 런 pid 430 (bash)'
kind "한 대시 긴 옵션으로 띄운 런 감독자" 440 '무인 런 pid 440 (bash)'
kind "다른 세션 id" 330 '다른 세션 pid 330 (node)'
kind "런의 프로세스" 340 '무인 런 pid 340 (node)'
kind "다른 세션의 자손" 320 '다른 세션 pid 320 (cat)'
kind "launchd 의 자손" 510 'launchd 에이전트 pid 510 (sleep)'

cmd 'pkill -9 -f http.server' ST_PIDS='220 230 330 610'; denied "2 자기 것과 다른 세션 것이 섞이면 거부된다"
r=$(reason)
check "2 자기 pid 만 같은 신호로 끄라고 한다" "${r##*: }" "kill -9 220 230"
lacks "2 환경의 비밀 값은 싣지 않는다" 'hunter2'
cmd 'pkill -f foo' ST_PIDS=320;                lacks "2 다른 프로세스의 명령줄은 싣지 않는다" 'hunter2'
says "2 자기 것이 없으면 pid 를 확인하라고 한다" 'pgrep -fl'
lacks "2 보호 대상을 끄는 명령은 권하지 않는다" 'kill 320'
cmd 'kill -HUP $(pgrep -f foo)' ST_PIDS='220 330'; denied "2 kill 에 넘기는 pgrep 의 매치도 본다"
says "2 그 kill 의 신호를 쓴다" 'kill -HUP 220'
cmd 'pkill -f foo' ST_PIDS='300 320 330 340 350 360 400'; says "2 다섯이 넘으면 나머지는 수로 적는다" '외 2개'
cmd "$INCIDENT" ST_PIDS='220 330';             denied "2 어긋난 형태에 보호 대상이 걸려도 거부된다"
lacks "2 그때는 순서만 고친 명령을 권하지 않는다" "$FIXED"
says "2 그때는 자기 pid 를 알려 준다" 'kill 220'
cmd 'pkill -f foo' ST_PIDS=300 ST_PGREP_RC=2;  quiet "2 조회가 실패하면 통과한다"

mkdir -p "$d/proc/330" "$d/proc/230"
printf 'A=1\0CLAUDE_CODE_SESSION_ID=sess-other\0API_KEY=hunter2-env\0' > "$d/proc/330/environ"
printf 'A=1\0CLAUDE_CODE_SESSION_ID=sess-me\0' > "$d/proc/230/environ"
cmd 'pkill -f foo' ST_OS=Linux ST_PIDS='230 330' CC_CMDS_PROCESS_KILL_PROC_ROOT="$d/proc"
denied "2 Linux 는 proc 의 환경을 읽는다"
says "2 Linux 의 자기 것과 남의 것을 가른다" '다른 세션 pid 330 (node)'
says "2 Linux 에서 자기 pid 를 알려 준다" 'kill 230'
cmd 'pkill -f foo' ST_OS=Linux ST_PIDS=510 CC_CMDS_PROCESS_KILL_PROC_ROOT="$d/proc"
quiet "2 Linux 는 launchd 를 보지 않는다"
check "2 Linux 는 launchctl 을 부르지 않는다" "$(cat "$d/launchctl.log")" ""

# --- 3 the lookup's words ------------------------------------------------------------------
cmd 'pkill -9 -I -q -f foo';                   asked "3 신호와 확인 옵션은 넘기지 않는다" '<-f><--><foo>'
cmd 'pkill --signal KILL -e -f foo' ST_OS=Linux; asked "3 Linux 전용 옵션은 넘기지 않는다" '<-f><--><foo>'
cmd 'killall -u ian -9 a.b c' ST_PIDS=;        asked "3 killall 은 이름마다 이스케이프해 찾는다" "$(printf '%s\n' '<-u><ian><-x><--><a\.b>' '<-u><ian><-x><--><c>')"
cmd 'killall -m "py.*"';                       asked "3 macOS 의 killall -m 은 정규식이다" '<--><py.*>'
cmd 'killall -r "py.*"' ST_OS=Linux;           asked "3 Linux 의 killall -r 은 정규식이다" '<--><py.*>'
cmd 'killall -u ian' ST_PIDS=300;              denied "3 이름 없는 killall -u 는 그 사용자 전체다"
asked "3 그 조회는 사용자만 넘긴다" '<-u><ian>'
late() {  # late <os> <command> <the pgrep words> — the lookup leaves the signal out and finds the match
  cmd "$2" ST_OS="$1" ST_PIDS=300;             denied "3 $1 에서 보호 대상을 찾는다: $2"
  asked "3 $1 의 조회: $2" "$3"
}
late Linux 'pkill -f -9 foo'                   '<-f><--><foo>'
late Linux 'pkill -f -TRAP foo'                '<-f><--><foo>'
late Linux 'pkill -u ian -KILL -f foo'         '<-u><ian><-f><--><foo>'
late Linux 'pkill -f -RTMIN+1 foo'             '<-f><--><foo>'
late Linux 'pkill -f -- -9 foo'                '<-f><--><foo>'
late Linux 'pkill -f -- 8080'                  '<-f><--><8080>'
late Linux 'pkill -- poll'                     '<--><poll>'
late Linux 'pkill -u $(id -u) -- 8080'         '<--><8080>'
late Linux 'pkill -f -$SIG foo'                '<-f><--><foo>'
late Linux 'pkill -m -f foo'                   '<-f><--><foo>'
late Linux 'killall -q -SEGV foo'              '<-x><--><foo>'
late Linux 'killall -io 5m foo'                '<-x><--><foo>'
late Linux 'killall -q -io 5m foo'             '<-x><--><foo>'
late Linux 'killall -IO foo'                   '<-x><--><foo>'
late Darwin 'killall -io foo'                  '<-x><--><foo>'
late Darwin 'killall -q -SEGV foo'             '<-x><--><foo>'
late Darwin 'killall -q -kill foo'             '<-x><--><foo>'
late Darwin 'killall -u ian -int foo'          '<-u><ian><-x><--><foo>'
cmd 'pkill -f -9 foo' ST_OS=Linux ST_PIDS='220 300'; says "3 자리가 뒤인 신호도 안내에 쓴다" 'kill -9 220'
cmd 'pkill -u ian -- 8080' ST_OS=Linux ST_PIDS='220 300'; r=$(reason)
check "3 -- 뒤의 숫자 패턴은 안내에 신호나 pid 로 쓰지 않는다" "${r##*: }" "kill 220"
cmd 'pkill -f -0 foo' ST_OS=Linux ST_PIDS=300; quiet "3 자리가 뒤인 신호 0 도 아무것도 끝내지 않는다"
cmd 'pkill -P 4242';                           asked "3 부모 pid 로 좁힌 것은 그대로 넘긴다" '<-P><4242>'

# --- 4 variables ---------------------------------------------------------------------------
cmd 'PORT=8080; pkill -f "http.server $PORT"'; quiet "4 같은 명령의 대입으로 풀린다"
asked "4 풀린 값으로 조회한다" '<-f><--><http.server 8080>'
cmd 'pkill -f "http.server $PORT"';            quiet "4 모르는 변수를 넓혀도 보호 대상이 없으면 통과한다"
asked "4 모르는 변수는 .* 로 넓힌다" '<-f><--><http.server .*>'
cmd 'pkill -f "$X"' ST_PIDS='220 300';         denied "4 넓혀서 보호 대상이 걸리면 거부된다"
says "4 값을 직접 쓰라고 한다" '값을 직접'
cmd "pkill -f 'a\$X'";                         asked "4 작은따옴표 안의 달러는 글자다" '<-f><--><a$X>'
cmd 'pkill -P "$PP" -f foo' ST_PIDS=300;       quiet "4 모르는 값으로 좁힌 것은 통과한다"
cmd 'pkill -u "$WHO" -f foo' ST_PIDS=300;      denied "4 모르는 사용자는 빼고 넓게 찾는다"
asked "4 그 조회에는 사용자가 없다" '<-f><--><foo>'
wide() {  # wide <command> <the pgrep words> [VAR=value...] — an unknown value is looked up without its limit
  local c="$1" w="$2"; shift 2
  cmd "$c" ST_PIDS=300 "$@";                   denied "4 모르는 값이면 넓게 찾는다: $c"
  asked "4 넓힌 조회: $c" "$w"
}
wide 'pkill -u $(id -u)'                       '<-f><--><.>'
wide 'pkill -9 -u "$(id -un)"'                 '<-f><--><.>'
wide 'pkill -U$(id -u)'                        '<-f><--><.>'
wide 'pkill -f -u $(id -u)'                    '<-f><-f><--><.>'
wide 'pkill -n -x -u $(id -u)'                 '<-f><--><.>'
wide 'pkill -P 42 -u $(id -u)'                 '<-P><42><-f><--><.>'
wide 'kill $(pgrep -u $(id -u))'               '<-f><--><.>'
wide 'killall -u $(whoami)'                    '<-f><--><.>'
wide 'killall -9 -u "$(id -un)"'               '<-f><--><.>'
wide 'pkill --newest --euid=$(id -u)'          '<-f><--><.>' ST_OS=Linux
wide 'killall --user $(whoami)'                '<-f><--><.>' ST_OS=Linux
wide 'pkill -n -f "srv $X"'                    '<-f><--><srv .*>'
wide 'pkill -o -u $(id -u) -f foo'             '<-f><--><foo>'
cmd 'pkill -u $(id -u)' ST_PIDS=610;           quiet "4 넓혀도 보호 대상이 없으면 통과한다"
cmd 'pkill -n -f srv';                         asked "4 모르는 값이 없으면 -n 은 남는다" '<-n><-f><--><srv>'
cmd 'pkill -v -f "$X"';                        denied "4 -v 와 모르는 변수는 거부된다"
cmd 'pkill -f "a[$X"' ST_PGREP_RC=2;           denied "4 넓힌 패턴이 해석되지 않으면 거부된다"
cmd 'pkill -f "a["' ST_PGREP_RC=2;             quiet "4 글자 그대로인 패턴의 오류는 통과한다"

# The stub `pgrep` answers whatever it is asked, so what `~` became is read from
# the words of the lookup.
cmd 'pkill -f ~/dev/app/server.js' HOME=/Users/x ST_PIDS=330; denied "4 따옴표 없는 ~/ 에 보호 대상이 걸리면 거부된다"
cmd 'APP=~/dev/app; pkill -f "$APP/server.js"' HOME=/Users/x ST_PIDS=330; denied "4 ~/ 를 담은 변수에 보호 대상이 걸리면 거부된다"
tilde() {  # tilde <command> <the pgrep words> [VAR=value...] — what the lookup reads `~` as
  local c="$1" w="$2"; shift 2
  cmd "$c" HOME=/Users/x "$@";                 asked "4 물결표의 조회: $c" "$w"
}
tilde 'pkill -f ~/dev/app/server.js'           '<-f><--></Users/x/dev/app/server.js>'
tilde 'APP=~/dev/app; pkill -f "$APP/server.js"' '<-f><--></Users/x/dev/app/server.js>'
tilde 'export APP=~/dev/app; pkill -f "$APP"'  '<-f><--></Users/x/dev/app>'
tilde 'P=~/a:~/b; pkill -f "$P"'               '<-f><--></Users/x/a:/Users/x/b>'
tilde 'P="q":~/b; pkill -f "$P"'               '<-f><--><q:/Users/x/b>'
tilde 'HOME=/w; pkill -f ~/x'                  '<-f><--></w/x>'
tilde "bash -c 'pkill -f ~/x'"                 '<-f><--></Users/x/x>'
tilde 'kill $(pgrep -f ~/x)'                   '<-f><--></Users/x/x>'
tilde 'pkill -f ~'                             '<-f><--></Users/x>'
tilde 'pkill -f ~/"my app"'                    '<-f><--></Users/x/my app>'
tilde 'pkill -f ~"/x"'                         '<-f><--></Users/x/x>'
tilde 'pkill -f ~:/x'                          '<-f><--></Users/x:/x>'
tilde 'P=a":"~/x; pkill -f "$P"'               '<-f><--><a:/Users/x/x>'
tilde 'P=a\:~/x; pkill -f "$P"'                '<-f><--><a:/Users/x/x>'
tilde $'pkill -f \\\n~/x'                      '<-f><--></Users/x/x>'
tilde $'pkill -f ~\\\n/x'                      '<-f><--></Users/x/x>'
tilde $'P=\\\n~/x; pkill -f "$P"'              '<-f><--></Users/x/x>'
tilde $'pkill -f a\\\n~/x'                     '<-f><--><a~/x>'
tilde "pkill -f '~/x'"                         '<-f><--><~/x>'
tilde 'pkill -f "~/x"'                         '<-f><--><~/x>'
tilde 'pkill -f \~/x'                          '<-f><--><~/x>'
tilde 'pkill -f ~\ x'                          '<-f><--><~ x>'
tilde 'pkill -f a~/x'                          '<-f><--><a~/x>'
tilde 'pkill -f a:~/x'                         '<-f><--><a:~/x>'
tilde 'pkill -f "a "b=~/x'                     '<-f><--><a b=~/x>'
tilde 'pkill -f ~bob/srv'                      '<-f><--><.*/srv>'
tilde 'pkill -f ~$WHO/srv'                     '<-f><--><.*.*/srv>'
tilde 'pkill -f ~/srv'                         '<-f><--><.*/srv>' HOME=
tilde 'pkill -F ~/run/x.pid'                   '<-F></Users/x/run/x.pid>'
tilde "pkill -F '~/x'"                         '<-F><~/x>'
fixes() {  # fixes <command> <the reordered command> — the advice reaches the same target
  cmd "$1" HOME=/Users/x;                      says "4 물결표를 지킨 고친 꼴: $1" "$2"
}
fixes "pkill -f '~/x' -n"                      "pkill -n -f '~/x'"
fixes 'pkill -f ~/"my app" -n'                 'pkill -n -f "$HOME/my app"'
fixes 'pkill -f ~bob/x -n'                     'pkill -n -f ~bob/x'
fixes 'pkill -f ~bob/"my app" -n'              "pkill -n -f ~bob/'my app'"
fixes 'pkill -f A=~bob/x -n'                   'pkill -n -f A=~bob/x'
fixes $'pkill -f \\\n~/x -n'                   'pkill -n -f "$HOME/x"'

# --- 5 calls that are not looked up ----------------------------------------------------------
for c in 'kill 1234' 'pgrep -f foo' 'pgrep -f foo -u ian' 'pgrep foo; kill -9 $!' 'pgrep foo; kill $$' \
  'pgrep foo; kill "$pid"' 'kill -0 $(pgrep foo)' 'kill -s 0 $(pgrep foo)' 'pgrep foo | xargs echo' \
  "echo 'pkill -f foo -n'" 'git commit -m "pkill -f foo -n"' 'man pkill' '# pkill -f foo -n' \
  $'cat <<EOF\npkill -f foo -n\n$(\nEOF'; do
  cmd "$c" ST_PIDS=300
  quiet "5 통과한다: ${c//$'\n'/ }"
  unasked "5 조회하지 않는다: ${c//$'\n'/ }"
done

# --- 6 what the hook cannot judge passes --------------------------------------------------------
cmd 'pkill -f "foo -n';                        quiet "6 닫히지 않은 따옴표는 통과한다"
run 'pkill { not json';                        quiet "6 깨진 입력은 통과한다"
run '["pkill -f foo -n"]';                     quiet "6 객체가 아닌 JSON 은 통과한다"
nojq="$d/bin"; mkdir -p "$nojq"
for t in cat dirname; do ln -s "$(command -v "$t")" "$nojq/$t"; done
bash_bin=$(command -v bash)
in=$(input "$INCIDENT")
out=$(printf '%s' "$in" | env -i PATH="$nojq" CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 "$bash_bin" "$HOOK" 2>"$d/err"); rc=$?; err=$(cat "$d/err")
quiet "6 jq 가 없으면 통과한다"
mkdir -p "$d/alone/hooks"; cp "$HOOK" "$d/alone/hooks/"
out=$(printf '%s' "$in" | bash "$d/alone/hooks/process-kill-pretool.sh" 2>"$d/err"); rc=$?; err=$(cat "$d/err")
quiet "6 분할기 파일이 없으면 통과한다"

# --- 7 the registration -----------------------------------------------------------------------------
reg() { jq -c "$1" "$HOOKS_JSON" 2>/dev/null; }
mine='select((.command // "") | contains("hooks/process-kill-pretool.sh"))'
check "7 모든 이벤트를 통틀어 항목이 정확히 하나" "$(reg "[.hooks[][]?.hooks[]? | $mine] | length")" "1"
check "7 그 항목은 PreToolUse 의 Bash matcher 아래에 있고 timeout 은 10 이다" \
  "$(reg "[.hooks.PreToolUse[] | select(.matcher == \"Bash\") | .hooks[] | $mine | .timeout]")" "[10]"
if [ -x "$HOOK" ]; then ok "7 훅 파일에 실행 비트가 있다"; else bad "7 실행 비트" "$HOOK"; fi

# --- 8 the real pgrep of macOS -------------------------------------------------------------------------
# What the whole rule rests on: options after the pattern become patterns. This
# only counts matches.
if [ "$(uname -s)" = Darwin ]; then
  P='cc-no-such-pattern-[z]zz9'; me=$(id -un)
  check "8 옵션이 앞이면 없는 패턴은 0개다" "$(/usr/bin/pgrep -u "$me" -n -f "$P" | wc -l | tr -d ' ')" "0"
  n=$(/usr/bin/pgrep -f "$P" -u "$me" -n | wc -l | tr -d ' ')
  if [ "$n" -ge 1 ]; then ok "8 옵션이 뒤면 없는 패턴에도 걸린다"; else bad "8 옵션이 뒤" "$n"; fi
fi

# --- 9 nothing was signalled ------------------------------------------------------------------------------
if [ -e "$d/killed.log" ]; then bad "9 훅은 pkill 과 killall 을 부르지 않는다" "$(cat "$d/killed.log")"; else ok "9 훅은 pkill 과 killall 을 부르지 않는다"; fi

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
