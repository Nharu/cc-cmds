#!/usr/bin/env bash
# Test the attention taps inside the banner funnel — the event tap in
# `cc_notify_fire`, the handled tap in `cc_notify_clear`, and the attachments the
# seats hand them — by driving the seats' own entry points: the question seat
# hook, the turn seat hook, the return hook, the gate (sourced only, against a fixture run) and the
# watcher.
#
# WHAT THIS SUITE READS. The spool root is a directory this suite creates and
# names through `CC_CMDS_ATTENTION_ROOT`, so every record lands where the
# assertions can count it and none reaches the account spool. The notifier is a
# PATH stub that logs its argv, and the host is pinned through
# `CC_CMDS_NOTIFY_HOST_OS`, so the Darwin branch is reached on every leg.
#
# THE PIPELINE VARIABLES ARE CLEARED FOR EVERY RUN. This suite may run inside an
# unattended stage, where the stage markers are exported and every seat would
# then refuse to fire; a stage case sets its marker explicitly.
#
# Usage: bash scripts/test-attention-funnel.sh

set -uo pipefail

# Every run below starts from `env -i` with its own values, so these three only
# keep this suite's own process from reaching the stage's ledger and manifest,
# a real banner or the dashboard server: the guard this repository asks of every
# suite that drives the gate family.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"
PLUGIN_ROOT="$repo_root/plugins/cc-cmds"
ORCH="$PLUGIN_ROOT/orchestrator"
ASK_HOOK="$PLUGIN_ROOT/hooks/session-ask-notify.sh"
TURN_HOOK="$PLUGIN_ROOT/hooks/session-turn-notify.sh"
RETURN_HOOK="$PLUGIN_ROOT/hooks/session-return-dismiss.sh"
GATE="$ORCH/gate.sh"
WATCH="$ORCH/watch.sh"

passed=0
failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
finish() {
  printf 'test-attention-funnel: %s passed, %s failed\n' "$passed" "$failed"
  [ "$failed" -eq 0 ]
  exit $?
}

JQ=$(command -v jq 2>/dev/null || true)
if [ -z "$JQ" ]; then
  echo "SKIP: jq not installed — the seats and the tap parse JSON and nothing can be driven without it"
  echo "test-attention-funnel: 0 passed, 0 failed"
  exit 0
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-attention-funnel.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# Attachments are made under TMPDIR, so the suite's own directory is where a
# leftover would show.
DETAIL_TMP="$WORK/tmp"
mkdir -p "$DETAIL_TMP"

BIN="$WORK/bin"
BIN_NO_NOTIFIER="$WORK/bin-nn"
mkdir -p "$BIN" "$BIN_NO_NOTIFIER"
cat > "$BIN/terminal-notifier" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CC_TEST_NOTIFY_LOG"
STUB
chmod +x "$BIN/terminal-notifier"
ln -s "$JQ" "$BIN/jq"
ln -s "$JQ" "$BIN_NO_NOTIFIER/jq"
PATH_FULL="$BIN:/usr/bin:/bin"
PATH_NO_NOTIFIER="$BIN_NO_NOTIFIER:/usr/bin:/bin"
NOTIFY_LOG="$WORK/notifier.log"
: > "$NOTIFY_LOG"
HOME_DIR="$WORK/home"
mkdir -p "$HOME_DIR"

# The emitter launches the notifier detached, so a write can land after the
# process that raised it has exited.
#
# notify_settle <want> [fixed-string] — waits until <want> lines of the log
# carry the string (any line when none is given). A watcher pass raises other
# banners of the run beside the one a case asserts on, and their detached writes
# land in no fixed order, so a case that counts one slot's lines has to wait for
# that slot's lines.
notify_lines_at_least() {
  local want="$1" pat="${2:-}" n
  if [ -n "$pat" ]; then
    n=$(grep -cF -- "$pat" "$NOTIFY_LOG" 2>/dev/null || true)
  else
    n=$(grep -c . "$NOTIFY_LOG" 2>/dev/null || true)
  fi
  [ "${n:-0}" -ge "$want" ]
}
notify_settle() {
  wait_until notify_lines_at_least "$@"
  return 0
}

ROOT=""
spool() {
  # spool [absent] — a new spool root for one case; `absent` names one that is
  # never created.
  ROOT="$WORK/spool.$RANDOM$RANDOM"
  if [ "${1:-}" != "absent" ]; then mkdir -p "$ROOT"; fi
}
n_events()  { find "$ROOT/events" -type f -name '*.json' 2>/dev/null | grep -c . || true; }
n_handled() { find "$ROOT/handled" -type f -name '*.json' 2>/dev/null | grep -c . || true; }
event_file() { find "$ROOT/events" -type f -name '*.json' 2>/dev/null | awk 'NR==1'; }
event_jq()  { local f; f=$(event_file); [ -n "$f" ] || { printf 'no-event'; return 0; }; jq -r "$1" "$f"; }
n_leftover_detail() { find "$DETAIL_TMP" -name 'cc-attention-detail.*' 2>/dev/null | grep -c . || true; }

# One hook run in a clean environment: HOME, TMPDIR, PATH and the spool root are
# the suite's own, and every pipeline marker is absent unless a case passes one.
hook_run() {
  local hook="$1" payload="$2" path="$3"; shift 3
  env -i HOME="$HOME_DIR" PATH="$path" TMPDIR="$DETAIL_TMP" \
      CC_CMDS_ATTENTION_ROOT="$ROOT" \
      CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" \
      CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 \
      CC_CMDS_NOTIFY_HOST_OS=Darwin \
      CC_TEST_NOTIFY_LOG="$NOTIFY_LOG" \
      XDG_STATE_HOME="$WORK/state" \
      "$@" < "$payload" > "$WORK/hook.out" 2> "$WORK/hook.err"
}
pay() { printf '%s' "$1" > "$WORK/payload.json"; printf '%s' "$WORK/payload.json"; }

SID="11111111-2222-3333-4444-555555555555"
AUQ_TWO='{"hook_event_name":"PreToolUse","session_id":"'"$SID"'","tool_name":"AskUserQuestion","tool_use_id":"toolu_01ABC","tool_input":{"questions":[{"header":"범위","question":"어디까지 바꿀까요?","multiSelect":false,"options":[{"label":"전부","description":"d"},{"label":"일부","description":"d"}]},{"header":"순서","question":"무엇부터 할까요?","multiSelect":true,"options":[{"label":"가","description":"d"},{"label":"나","description":"d"}]}]}}'

# --------------------------------------------------------------------------
# 1. The question seat — AskUserQuestion.
# --------------------------------------------------------------------------
spool
hook_run "$ASK_HOOK" "$(pay "$AUQ_TWO")" "$PATH_FULL" bash "$ASK_HOOK"
check "1 질문 좌석 훅의 종료 상태" "$?" "0"
check "1 질문 좌석 훅의 출력 없음" "$(cat "$WORK/hook.out" "$WORK/hook.err" | wc -c | tr -d ' ')" "0"
check "1 auq 사건 하나" "$(n_events)" "1"
check "1 사건 종류" "$(event_jq .kind)" "auq"
check "1 본문은 두 질문의 전체 문면" "$(event_jq .body)" "범위 — 어디까지 바꿀까요?
순서 — 무엇부터 할까요?"
check "1 답 대상의 도구 호출 id" "$(event_jq .reply.tool_use_id)" "toolu_01ABC"
check "1 답 대상의 다중 선택 여부" "$(event_jq '[.reply.questions[].multi_select] | map(tostring) | join(",")')" "false,true"
check "1 답 대상의 선택지 라벨" "$(event_jq '[.reply.questions[0].options[].label] | join(",")')" "전부,일부"
check "1 답할 수 있음" "$(event_jq .actionable)" "true"
check "1 auq 는 선택지와 텍스트를 받음" "$(event_jq '.accepts | join(",")')" "option,text"
check "1 슬롯은 세션 그룹" "$(event_jq .slot)" "cc-cmds-session-$SID"
check "1 첨부 파일이 남지 않음" "$(n_leftover_detail)" "0"

# An approval-shaped question anywhere in the call — here the second one — leaves
# the event answerable: the dialog's event is an approval's one remote route.
spool
APPR_SECOND=$(printf '%s' "$AUQ_TWO" | jq -c '.tool_input.questions[1].question = "승인 J-1a2b3c4d — 계속할까요?"')
hook_run "$ASK_HOOK" "$(pay "$APPR_SECOND")" "$PATH_FULL" bash "$ASK_HOOK"
check "1 둘째 질문이 승인 모양이어도 사건은 남는다" "$(n_events)" "1"
check "1 둘째 질문이 승인 모양이어도 답할 수 있음" "$(event_jq .actionable)" "true"

# The seats that must not fire leave no event.
spool
hook_run "$ASK_HOOK" "$(pay "$(printf '%s' "$AUQ_TWO" | jq -c '.agent_id = "agent-1"')")" "$PATH_FULL" bash "$ASK_HOOK"
check "1 띄운 에이전트에서는 사건 0" "$(n_events)" "0"
hook_run "$ASK_HOOK" "$(pay "$AUQ_TWO")" "$PATH_FULL" CC_PIPELINE_STAGE_ID='A#1' bash "$ASK_HOOK"
check "1 스테이지 표지가 있으면 사건 0" "$(n_events)" "0"
hook_run "$ASK_HOOK" "$(pay "$AUQ_TWO")" "$PATH_FULL" CC_CMDS_SESSION_NOTIFY=0 bash "$ASK_HOOK"
check "1 스위치가 꺼지면 사건 0" "$(n_events)" "0"
check "1 사건이 없는 길에서도 첨부 파일이 남지 않음" "$(n_leftover_detail)" "0"

# --------------------------------------------------------------------------
# 2. The question seat — the question form's call.
# --------------------------------------------------------------------------
FORM_STDIN='{"hook_event_name":"PreToolUse","session_id":"'"$SID"'","tool_name":"mcp__cc-cmds__question_form","tool_input":{"questions":[{"header":"범위","question":"어디까지 바꿀까요?"},{"header":"순서","question":"무엇부터 할까요?"}]}}'
FORM_ARG='{"form_id":"form-abc","questions":[{"id":"q1","header":"범위","question":"어디까지 바꿀까요?","kind":"single","conditional":false,"allow_other":false,"options":[{"label":"전부"},{"label":"일부"}]},{"id":"q2","header":"순서","question":"무엇부터 할까요?","kind":"single","conditional":false,"allow_other":false,"options":[{"label":"가"}]}]}'
spool
hook_run "$ASK_HOOK" "$(pay "$FORM_STDIN")" "$PATH_FULL" bash "$ASK_HOOK" "$FORM_ARG"
check "2 질문지 사건 하나" "$(n_events)" "1"
check "2 사건 종류" "$(event_jq .kind)" "question-form"
check "2 답 대상의 질문지 id" "$(event_jq .reply.form_id)" "form-abc"
check "2 답 대상의 질문 id" "$(event_jq '[.reply.questions[].id] | join(",")')" "q1,q2"
check "2 단일 선택만 있으면 답할 수 있음" "$(event_jq .actionable)" "true"
check "2 기타 입력 없는 단일 선택만 있으면 선택지만 받음" "$(event_jq '.accepts | join(",")')" "option"
check "2 답 대상 질문 항목이 종류와 기타 입력 여부를 실음" \
  "$(event_jq '[.reply.questions[] | "\(.kind)/\(.allow_other)"] | join(",")')" "single/false,single/false"
check "2 본문은 전체 문면" "$(event_jq .body)" "범위 — 어디까지 바꿀까요?
순서 — 무엇부터 할까요?"

form_case() {
  # form_case <label> <jq filter on FORM_ARG> <want actionable> <want accepts>
  spool
  hook_run "$ASK_HOOK" "$(pay "$FORM_STDIN")" "$PATH_FULL" bash "$ASK_HOOK" \
    "$(printf '%s' "$FORM_ARG" | jq -c "$2")"
  check "2 $1: 답할 수 있음" "$(event_jq .actionable)" "$3"
  check "2 $1: accepts" "$(event_jq '.accepts | join(",")')" "$4"
}
form_case "기타 입력을 받는 단일 선택" '.questions[0].allow_other = true' true "option,text"
form_case "자유 입력 질문" '.questions[1] |= (.kind = "text" | .options = [])' true "text"
form_case "자유 입력과 기타 입력" \
  '.questions[0].allow_other = true | .questions[1] |= (.kind = "text" | .options = [])' true "text"
form_case "allow_other 를 적지 않은 질문" '.questions[0] |= del(.allow_other)' true "option"
check "2 allow_other 를 적지 않은 질문: 답 대상은 거짓으로 실음" \
  "$(event_jq '.reply.questions[0].allow_other')" "false"
form_case "복수 선택 질문" '.questions[1].kind = "multi"' false ""
check "2 복수 선택 질문: 답 대상은 그 종류를 그대로 실음" "$(event_jq '.reply.questions[1].kind')" "multi"
form_case "조건부 질문" '.questions[1].conditional = true' false ""
form_case "조건부 자유 입력 질문" \
  '.questions[1] |= (.kind = "text" | .options = [] | .conditional = true)' false ""
spool
hook_run "$ASK_HOOK" "$(pay "$FORM_STDIN")" "$PATH_FULL" bash "$ASK_HOOK"
check "2 추가 인자가 없어도 질문지 사건" "$(event_jq .kind)" "question-form"
check "2 추가 인자가 없으면 답 대상 없음" "$(event_jq .reply)" "null"
check "2 추가 인자가 없으면 답할 수 없음" "$(event_jq .actionable)" "false"
check "2 첨부 파일이 남지 않음" "$(n_leftover_detail)" "0"

# --------------------------------------------------------------------------
# 2b. The turn seat — the reply target follows the session's forward index.
# --------------------------------------------------------------------------
TURN_PAY='{"session_id":"'"$SID"'","last_assistant_message":"본문 한 줄.\n**cc-cmds 차례 넘김**: 다음 지시를 기다립니다"}'
TURN_INDEX="$WORK/state/cc-cmds/session/$SID"
TURN_RID="R-turn-index-0001"
TURN_RUN_DIR="$WORK/state/cc-cmds/run/$TURN_RID"
turn_case() {
  # turn_case <label> — one marked turn; the notifier log holds its argv after.
  : > "$NOTIFY_LOG"
  spool
  hook_run "$TURN_HOOK" "$(pay "$TURN_PAY")" "$PATH_FULL" bash "$TURN_HOOK"
  check "2b $1: 종료 상태" "$?" "0"
  check "2b $1: 출력 없음" "$(cat "$WORK/hook.out" "$WORK/hook.err" | wc -c | tr -d ' ')" "0"
  check "2b $1: 첨부 파일이 남지 않음" "$(n_leftover_detail)" "0"
  notify_settle 1
}
rm -f "$TURN_INDEX"
turn_case "색인 없음"
check "2b 색인 없음: 사건 하나" "$(n_events)" "1"
check "2b 색인 없음: 답 대상은 차례 넘김" "$(event_jq .reply.surface)" "turn"
check "2b 색인 없음: 답 대상의 세션" "$(event_jq .reply.session_id)" "$SID"
check "2b 색인 없음: 답할 수 있음" "$(event_jq .actionable)" "true"
check "2b 색인 없음: 텍스트만 받음" "$(event_jq '.accepts | join(",")')" "text"
argv_attached=$(cat "$NOTIFY_LOG")

mkdir -p "${TURN_INDEX%/*}" "$TURN_RUN_DIR"
printf 'not a run id!\n%s\n' "$TURN_RID" > "$TURN_INDEX"
turn_case "런 디렉터리가 있는 런이 색인에 있음"
check "2b 런이 있음: 사건 하나" "$(n_events)" "1"
check "2b 런이 있음: 답 대상 없음" "$(event_jq .reply)" "null"
check "2b 런이 있음: 답할 수 없음" "$(event_jq .actionable)" "false"
check "2b 런이 있음: accepts 비어 있음" "$(event_jq '.accepts | length')" "0"
argv_plain=$(cat "$NOTIFY_LOG")
check "2b 첨부 유무와 무관하게 알림 도구 argv 가 같다" "$argv_attached" "$argv_plain"
check "2b argv 비교가 빈 값이 아니다" "$([ -n "$argv_plain" ] && echo yes || echo no)" "yes"

rmdir "$TURN_RUN_DIR"
turn_case "색인에 있으나 런 디렉터리가 없음"
check "2b 런 디렉터리 없음: 답 대상은 차례 넘김" "$(event_jq .reply.surface)" "turn"
check "2b 런 디렉터리 없음: 텍스트만 받음" "$(event_jq '.accepts | join(",")')" "text"
rm -f "$TURN_INDEX"

: > "$NOTIFY_LOG"
spool
hook_run "$TURN_HOOK" "$(pay "$TURN_PAY")" "$PATH_FULL" CC_CMDS_SESSION_NOTIFY=0 bash "$TURN_HOOK"
check "2b 스위치가 꺼지면 사건 0" "$(n_events)" "0"
check "2b 스위치가 꺼지면 첨부 파일이 남지 않음" "$(n_leftover_detail)" "0"

# --------------------------------------------------------------------------
# 3. The return hook closes the session's slot.
# --------------------------------------------------------------------------
spool
hook_run "$RETURN_HOOK" \
  "$(pay '{"hook_event_name":"UserPromptSubmit","session_id":"'"$SID"'","prompt":"다음으로 가자"}')" \
  "$PATH_FULL" CC_CMDS_NOTIFY_DISMISS_SYNC=1 bash "$RETURN_HOOK"
check "3 귀환 훅의 종료 상태" "$?" "0"
ret=$(find "$ROOT/handled" -type f -name '*.json' 2>/dev/null \
      | while IFS= read -r f; do jq -r 'select(.slot == "cc-cmds-session-'"$SID"'") | .cause' "$f"; done)
check "3 그 세션 슬롯의 return 처리 표지" "$ret" "return"

# --------------------------------------------------------------------------
# 4. The banner function itself: the tokens without events, a host without the
#    notifier, and the notifier's argv with and without a spool.
# --------------------------------------------------------------------------
emit_run() {
  # emit_run <path> <cmd...> — run emitter calls in a clean shell.
  local path="$1"; shift
  env -i HOME="$HOME_DIR" PATH="$path" TMPDIR="$DETAIL_TMP" \
      CC_CMDS_ATTENTION_ROOT="$ROOT" CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 \
      CC_CMDS_NOTIFY_HOST_OS=Darwin CC_TEST_NOTIFY_LOG="$NOTIFY_LOG" \
      CC_NOTIFY_SESSION_ID="$SID" RUN_ID=R-funnel \
      bash -c '. "$1"; shift; "$@"' emit "$ORCH/notify-run.sh" "$@"
}
spool
emit_run "$PATH_FULL" cc_notify_fire focus-guide "안내" >/dev/null 2>&1
check "4 클릭 안내는 사건 0" "$(n_events)" "0"
# The run's one waiting banner is the run's remote entry too: it raises one
# `run-blocked` event, which no reply can answer.
emit_run "$PATH_FULL" cc_notify_fire answer-run "런이 사람을 기다립니다" >/dev/null 2>&1
check "4 런의 대기 배너는 run-blocked 사건 하나" \
  "$(n_events)/$(jq -r '.kind' "$ROOT"/events/*.json 2>/dev/null | tr -d '\n')" "1/run-blocked"

spool
out=$(emit_run "$PATH_NO_NOTIFIER" cc_notify_fire session-turn "차례" 2>&1; printf 'rc=%s' "$?")
check "4 알림 도구가 없어도 사건이 생긴다" "$(n_events)" "1"
check "4 알림 도구가 없을 때 배너 함수의 출력과 종료 상태" "$out" "rc=0"

argv_of() {
  # argv_of <root-mode> — the notifier argv for one fixed call.
  : > "$NOTIFY_LOG"
  spool "$1"
  emit_run "$PATH_FULL" cc_notify_fire hands "막혔습니다 — 손대세요" park-S1 >/dev/null 2>&1
  notify_settle 1
  cat "$NOTIFY_LOG"
}
with_root=$(argv_of present)
without_root=$(argv_of absent)
check "4 스풀이 있을 때와 없을 때 알림 도구 argv 가 같다" "$with_root" "$without_root"
check "4 argv 비교가 빈 값이 아니다" "$([ -n "$with_root" ] && echo yes || echo no)" "yes"

# An attachment handed to a call that returns before the tap is removed.
spool
d=$(env -i TMPDIR="$DETAIL_TMP" PATH="$PATH_FULL" bash -c '. "$1"; cc_attention_detail_make "{}"' x "$ORCH/notify-run.sh")
env -i HOME="$HOME_DIR" PATH="$PATH_FULL" CC_CMDS_ATTENTION_ROOT="$ROOT" CC_CMDS_NOTIFY_HOST_OS=Linux \
  CC_NOTIFY_ATTENTION_DETAIL="$d" bash -c '. "$1"; cc_notify_fire ended "끝"' x "$ORCH/notify-run.sh" >/dev/null 2>&1
check "4 Darwin 이 아닌 호스트에서 첨부를 지운다" "$([ -e "$d" ] && echo left || echo gone)" "gone"
d=$(env -i TMPDIR="$DETAIL_TMP" PATH="$PATH_FULL" bash -c '. "$1"; cc_attention_detail_make "{}"' x "$ORCH/notify-run.sh")
env -i HOME="$HOME_DIR" PATH="$PATH_FULL" CC_CMDS_ATTENTION_ROOT="$ROOT" CC_CMDS_NOTIFY_HOST_OS=Darwin \
  CC_CMDS_AUTOPILOT_NOTIFY=0 CC_NOTIFY_ATTENTION_DETAIL="$d" \
  bash -c '. "$1"; cc_notify_fire ended "끝"' x "$ORCH/notify-run.sh" >/dev/null 2>&1
check "4 꺼진 스위치에서 첨부를 지운다" "$([ -e "$d" ] && echo left || echo gone)" "gone"
check "4 그 두 길은 사건 0" "$(n_events)" "0"

# The library is read only inside the tap helper's child shell, so its
# top-level names never land in the shell that sourced the banner file.
defs=$(env -i HOME="$HOME_DIR" PATH="$PATH_FULL" bash -c \
  '. "$1"; type -t cc_attention_emit; type -t cc_attention_handled; true' x "$ORCH/notify-run.sh" 2>/dev/null)
check "4 배너 파일을 읽은 셸에 탭 함수가 정의되지 않는다" "$defs" ""

# --------------------------------------------------------------------------
# 5. The gate and the watcher on one fixture run.
# --------------------------------------------------------------------------
RID="R-funnel-0001"
AID="J-1a2b3c4d"
FULLQ="이 판단을 받아들일까요? 근거는 길고 원장 행에는 발췌만 실립니다 — 전체 문면은 사이드카에 있습니다"
EXCERPT="이 판단을 받아들일까요?"
CANON="승인 $AID — $FULLQ"

fixture_run() {
  # fixture_run — a base with the ledger, the authorization record and the
  # sidecar block of one waiting judgment approval, under a fresh case dir.
  # fixture_run <fields> puts other fields in place of `절단점=판단` — another
  # cut for an act approval, or a judgment class beside the cut.
  local fields="${1:-절단점=판단}"
  FX="$WORK/fx.$RANDOM$RANDOM"
  BASE_DIR="$FX/base"
  RUN_DIR_FX="$FX/runs/$RID"
  LEDGER_FX="$BASE_DIR/docs/pipeline-run/$RID.md"
  GRANT_FX="$BASE_DIR/docs/pipeline-grant/$RID.md"
  mkdir -p "$BASE_DIR/docs/pipeline-run" "$BASE_DIR/docs/pipeline-grant" "$RUN_DIR_FX"
  printf '# 인가\n' > "$GRANT_FX"
  printf -- '- `승인` | 승인 id=%s | 상태=대기 | %s | 막는 세그먼트=S1 | 질문 문면=%s\n' \
    "$AID" "$fields" "$EXCERPT" > "$LEDGER_FX"
  printf '%s\n' 1577836800 > "$RUN_DIR_FX/started-at"
  gate_src 'gate_approval_sidecar_write "$AID" issue 질문 "$FULLQ"' >/dev/null 2>&1
}
gate_src() {
  # gate_src <script> [env...] — run a script against the gate sourced only,
  # with the fixture run's paths, in a clean environment.
  local script="$1"; shift
  env -i HOME="$HOME_DIR" PATH="$PATH_FULL" TMPDIR="$DETAIL_TMP" \
      CC_CMDS_ATTENTION_ROOT="$ROOT" CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 \
      CC_CMDS_NOTIFY_HOST_OS=Darwin CC_TEST_NOTIFY_LOG="$NOTIFY_LOG" \
      AID="$AID" FULLQ="$FULLQ" FX_BASE="$BASE_DIR" FX_RID="$RID" \
      FX_RD="$RUN_DIR_FX" FX_LG="$LEDGER_FX" FX_GR="$GRANT_FX" \
      CC_GATE_SOURCE_ONLY=1 "$@" \
      bash -c '
        g=$1; s=$2
        set --
        . "$g" >/dev/null 2>&1 || exit 3
        set +e
        unset CC_GATE_SOURCE_ONLY
        BASE=$FX_BASE; RUN_ID=$FX_RID; RUN_DIR=$FX_RD; LEDGER=$FX_LG; GRANT=$FX_GR
        eval "$s"
      ' gate-src "$GATE" "$script"
}
watch_pass() {
  env -i HOME="$HOME_DIR" PATH="$PATH_FULL" TMPDIR="$DETAIL_TMP" \
      CC_CMDS_ATTENTION_ROOT="$ROOT" CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 \
      CC_CMDS_NOTIFY_HOST_OS=Darwin CC_TEST_NOTIFY_LOG="$NOTIFY_LOG" \
      FLEET_PACE_ROOT="$WORK/pace" XDG_STATE_HOME="$WORK/state" "$@" \
      bash "$WATCH" --run-dir "$RUN_DIR_FX" --ledger "$LEDGER_FX" --once >/dev/null 2>&1
}
WSLOT="cc-cmds-autopilot-$RID-답"
# A watcher pass can raise other banners of the run as well, so the run slot's
# events are picked by their slot.
wait_files() {
  local f
  { find "$ROOT/events" -type f -name '*.json' 2>/dev/null || true; } | while IFS= read -r f; do
    [ "$(jq -r '.slot' "$f" 2>/dev/null)" = "$WSLOT" ] && printf '%s\n' "$f"
  done
  return 0
}
wait_jq() { local f; f=$(wait_files | awk 'NR==1'); [ -n "$f" ] || { printf 'no-event'; return 0; }; jq -r "$1" "$f"; }
appr_files() { find "$ROOT/events" -type f -name "*.appr.$RID.$AID.json" 2>/dev/null; }
WAIT_BODY="런이 사람을 기다립니다 — 대기 1건 · 「"

# The gate's own helper derives the canonical question from the sidecar.
spool
fixture_run
check "5 게이트의 정규 질문은 사이드카의 전체 문면" \
  "$(gate_src 'gate_approval_canon_question "$AID"')" "$CANON"
check "5 행이 없는 승인 id 는 빈 출력과 0" \
  "$(gate_src 'gate_approval_canon_question J-ffffffff; printf "rc=%s" "$?"')" "rc=0"

# The router seat's approval does not go on the run's waiting list at the gate:
# the gate only writes its id to the terminal-line marker, because the question
# was printed to the seat's own terminal. The watcher's next pass lists it, and
# the run's one waiting slot raises one run-blocked event: no reply target, not
# answerable — the approval is answered remotely through the seat's dialog once
# it is asked. No approval event of its own is left.
spool
fixture_run
: > "$NOTIFY_LOG"
gate_src 'gate_notify_approval "$AID" "$FULLQ — alias / 커밋 / 워크트리쓰기"' >/dev/null 2>&1
sleep 0.3
check "5 게이트 자리 — 대기 목록에 올리지 않는다" \
  "$([ -e "$RUN_DIR_FX/notify.run-wait" ] && echo 있음 || echo 없음)" "없음"
check "5 게이트 자리 — 사건도 로컬 배너도 없다" "$(n_events)/$(grep -c . "$NOTIFY_LOG" || true)" "0/0"
check "5 게이트 자리 — 터미널 줄 표지에 승인 id 가 오른다" \
  "$(cat "$RUN_DIR_FX/watch.announced-approvals" 2>/dev/null)" "$AID"
watch_pass
notify_settle 1 "-group $WSLOT "
check "5 게이트가 연 승인은 감시자 패스에 런 칸 사건 하나" "$(wait_files | grep -c . || true)" "1"
check "5 게이트가 연 승인 — 사건 종류는 run-blocked" "$(wait_jq .kind)" "run-blocked"
check "5 게이트가 연 승인 — 답할 수 없음" "$(wait_jq .actionable)/$(wait_jq '.accepts | length')" "false/0"
check "5 게이트가 연 승인 — 승인 id 별 사건이 없다" "$(appr_files | grep -c . || true)" "0"
check "5 게이트가 연 승인 — 사건 본문은 사이드카의 정규 질문" "$(wait_jq .body)" "${WAIT_BODY}${CANON}」"
check "5 게이트가 연 승인 — 로컬 배너는 런 칸에 하나" \
  "$(grep -cF -- "-group $WSLOT " "$NOTIFY_LOG" || true)/$(grep -cF -- "-group cc-cmds-autopilot-$RID-$AID " "$NOTIFY_LOG" || true)" "1/0"
check "5 게이트가 연 승인 — 대기 목록에 승인 id 로 오른다" \
  "$(cut -f1,2 "$RUN_DIR_FX/notify.run-wait" 2>/dev/null | tr '\t' ' ')" "$AID 대기"
check "5 게이트 자리의 첨부 파일이 남지 않음" "$(n_leftover_detail)" "0"

spool
fixture_run
gate_src 'gate_notify_approval "$AID" "$FULLQ"' CC_PIPELINE_STAGE_ID='A#1' >/dev/null 2>&1
check "5 스테이지 좌석에서는 사건 0" "$(n_events)" "0"

# Closing the approval takes it off the list; with nothing left the run slot's
# event is closed by a `clear` marker.
spool
fixture_run
watch_pass
gate_src 'cc_notify_wait_drop "$AID"' >/dev/null 2>&1
check "5 라우터 좌석의 승인 닫기는 런 칸 사건을 닫는다" \
  "$(find "$ROOT/handled" -type f -name '*.json' 2>/dev/null | while IFS= read -r f; do jq -r '.slot + " " + .cause' "$f"; done | LC_ALL=C sort -u)" \
  "$WSLOT clear"
check "5 닫은 뒤 대기 목록이 없다" "$([ -e "$RUN_DIR_FX/notify.run-wait" ] && echo 있음 || echo 없음)" "없음"

# The watcher: a stage opened this approval, so only the watcher's pass lists
# it, and the run slot's event is the same run-blocked one, carrying the
# sidecar's full question.
spool
fixture_run
watch_pass
check "5 감시자의 승인은 런 칸 사건 하나" "$(wait_files | grep -c . || true)" "1"
check "5 감시자 자리 — 사건 종류는 run-blocked" "$(wait_jq .kind)" "run-blocked"
check "5 감시자 자리 — 답할 수 없음" "$(wait_jq .actionable)" "false"
check "5 감시자 자리 — 사건 본문은 사이드카의 정규 질문" "$(wait_jq .body)" "${WAIT_BODY}${CANON}」"
check "5 감시자 자리 — 승인 id 별 사건이 없다" "$(appr_files | grep -c . || true)" "0"
check "5 감시자는 게이트의 진입 기록을 남기지 않음" "$([ -e "$RUN_DIR_FX/ledger-path" ] && echo written || echo none)" "none"
check "5 감시자 자리의 첨부 파일이 남지 않음" "$(n_leftover_detail)" "0"

# A visual approval and an act approval are listed the same way: whatever the
# approval, the run slot's event is not answerable. Each is seen opened by the
# gate and by a stage, and the watcher's pass lists both.
for site in gate watch; do
  for fields in '절단점=판단 | 판단 부류=시각-승인' '절단점=커밋'; do
    spool
    fixture_run "$fields"
    case "$site" in
      gate) gate_src 'gate_notify_approval "$AID" "$FULLQ"' >/dev/null 2>&1; watch_pass ;;
      watch) watch_pass ;;
    esac
    check "5 $site 자리 — $fields 도 런 칸의 run-blocked 하나" \
      "$(wait_files | grep -c . || true)/$(wait_jq .kind)/$(wait_jq .actionable)" "1/run-blocked/false"
  done
done
check "5 게이트 첨부 함수는 행 없는 승인에서 1" \
  "$(gate_src 'gate_approval_attach_json J-ffffffff; printf "rc=%s" "$?"')" "rc=1"

# Both orders. The gate puts nothing on the list whichever site comes first,
# and the watcher lists the approval once: one banner, one event, one line.
for order in gate-watch watch-gate; do
  spool
  fixture_run
  : > "$NOTIFY_LOG"
  case "$order" in
    gate-watch) gate_src 'gate_notify_approval "$AID" "$FULLQ"' >/dev/null 2>&1; watch_pass ;;
    watch-gate) watch_pass; gate_src 'gate_notify_approval "$AID" "$FULLQ"' >/dev/null 2>&1 ;;
  esac
  notify_settle 1 "-group $WSLOT "
  sleep 0.5
  check "5 $order — 런 칸 배너는 한 번" "$(grep -cF -- "-group $WSLOT " "$NOTIFY_LOG" || true)" "1"
  check "5 $order — 런 칸 사건은 하나" "$(wait_files | grep -c . || true)" "1"
  check "5 $order — 대기 목록은 한 줄" "$(grep -c . "$RUN_DIR_FX/notify.run-wait" 2>/dev/null || true)" "1"
done
check "5 첨부 파일이 어느 길로든 남지 않음" "$(n_leftover_detail)" "0"

# The seat opens an approval and asks it in the same turn, before any watcher
# pass. The gate's call leaves the id in the terminal-line marker and nothing on
# the list; the question hook links the ask to the approval through that marker
# and marks it `물음`; the next watcher pass adds no `대기` line and raises no
# run banner over the dialog's. The run sits under the suite's state root, where
# the session index the hook reads names it.
spool
fixture_run
RUN_DIR_FX="$WORK/state/cc-cmds/run/$RID"
rm -rf "$RUN_DIR_FX"
mkdir -p "$RUN_DIR_FX" "$WORK/state/cc-cmds/session"
printf '%s\n' 1577836800 > "$RUN_DIR_FX/started-at"
printf '%s\n' "$RID" > "$WORK/state/cc-cmds/session/$SID"
: > "$NOTIFY_LOG"
gate_src 'gate_notify_approval "$AID" "$FULLQ"' >/dev/null 2>&1
check "5 좌석이 먼저 묻는 승인 — 게이트 호출 뒤 터미널 줄 표지에 id" \
  "$(cat "$RUN_DIR_FX/watch.announced-approvals" 2>/dev/null)" "$AID"
check "5 좌석이 먼저 묻는 승인 — 게이트 호출 뒤 목록 줄이 없다" \
  "$([ -e "$RUN_DIR_FX/notify.run-wait" ] && echo 있음 || echo 없음)" "없음"
ASK_APPR=$(jq -cn --arg sid "$SID" --arg q "$CANON" '{hook_event_name: "PreToolUse", session_id: $sid,
  tool_name: "AskUserQuestion", tool_use_id: "toolu_appr",
  tool_input: {questions: [{header: "승인", question: $q, multiSelect: false,
    options: [{label: "승인", description: "d"}, {label: "거부", description: "d"}]}]}}')
hook_run "$ASK_HOOK" "$(pay "$ASK_APPR")" "$PATH_FULL" bash "$ASK_HOOK"
notify_settle 1 "-group $WSLOT "
check "5 좌석이 먼저 묻는 승인 — 질문 훅이 물음으로 올린다" \
  "$(cut -f1,2 "$RUN_DIR_FX/notify.run-wait" 2>/dev/null | tr '\t' ' ')" "$AID 물음"
ask_fires=$(grep -cF -- "-group $WSLOT " "$NOTIFY_LOG" || true)
watch_pass
sleep 0.5
check "5 좌석이 먼저 묻는 승인 — 다음 감시자 패스는 대기를 더하지 않는다" \
  "$(cut -f1,2 "$RUN_DIR_FX/notify.run-wait" 2>/dev/null | tr '\t' ' ')" "$AID 물음"
check "5 좌석이 먼저 묻는 승인 — 다음 감시자 패스는 런 배너를 띄우지 않는다" \
  "$(grep -cF -- "-group $WSLOT " "$NOTIFY_LOG" || true)" "$ask_fires"
check "5 좌석이 먼저 묻는 승인 — 런 대기 사건이 없다" \
  "$(wait_files | while IFS= read -r f; do jq -r .kind "$f"; done | grep -c '^run-blocked$' || true)" "0"

finish
