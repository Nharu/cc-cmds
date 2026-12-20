#!/usr/bin/env bash
# Test the return hook — plugins/cc-cmds/hooks/session-return-dismiss.sh — and
# the `dismiss` subcommand of the active-notify helper it calls.
#
# WHAT THIS SUITE CAN AND CANNOT SEE. It drives the hook the way the harness
# does — a JSON payload on stdin — against a STATEFUL terminal-notifier stub on
# PATH, and reads back the stub's table, its argv log, the hook's exit status and
# its stdout/stderr byte counts. It cannot see a screen, and whether `@` and `.`
# survive the real binary's `-group`/`-list`/`-remove` round trip is a separate
# measurement this suite does not replace.
#
# THE STUB keeps a table in the shape `-list ALL` prints (a header line, then
# tab-separated rows whose first column is the group): `-group` replaces the
# row of that group, a banner without a group appends a row whose first column
# is empty, `-remove` deletes exact matches only, and every call is logged. It
# takes a lock, because the seat clear runs detached and races the
# `-list ALL`/`-remove` pass of `notify.sh dismiss`. The log line is written
# after the table change, so waiting for it waits for the change to land.
#
# THE BANNERS ARE SEEDED THROUGH THE REAL ENTRY POINTS — `notify.sh arm` /
# `fire-now` for single, `--count=3` and repeat, and the seat-1 hook for the
# session slot — for two sessions whose ids are in a prefix relation (`abc`
# and `abc-x`). `armed_at` is a whole second, so two ARMs in the same second
# would give their first fires the same `@<armed_at>.1` group; the seed rewrites
# `armed_at` between ARMs instead of sleeping, and asserts that session A holds
# at least two `@` rows before any case acts.
#
# EVERY CASE ASSERTS THREE THINGS. (U1) exit 0 and zero bytes on stdout and
# stderr — a `UserPromptSubmit` hook's stdout reaches the model. (U2) both
# sessions' ARM flags are byte-identical (cksum) before and after. (U3) unless
# the case says otherwise, every row that is not session A's — session B's, the
# permission-test bypass row, the row without a group, the autopilot rows — is
# byte-identical. "Dismisses A" means A's slot, every `A@*` row and A's seat row
# are gone; "dismisses nothing" means the table is byte-identical and the stub
# log holds no `-list` or `-remove` line.
#
# THE PIPELINE VARIABLES ARE UNSET FOR EVERY RUN except the cases that set one:
# run from inside a stage, they would make every hook exit early and every
# negative assertion pass for the wrong reason. HOME is a directory under the
# work directory for the same reason the spool root is: nothing this suite
# starts can reach the account's state.
#
# THE HANDLED MARKERS. With a spool root that exists, a dismissal of session A
# leaves exactly the pair of active-notify markers with cause `return` — the
# exact slot and the `<slot>@` prefix — on any host and without
# terminal-notifier; the switch and the stage markers stop them with the rest.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"
PLUGIN_ROOT="$repo_root/plugins/cc-cmds"
HOOK="$PLUGIN_ROOT/hooks/session-return-dismiss.sh"
SEAT1="$PLUGIN_ROOT/hooks/session-ask-notify.sh"
SEAT2="$PLUGIN_ROOT/hooks/session-turn-notify.sh"
NOTIFY_SH="$PLUGIN_ROOT/skills/active-notify/scripts/notify.sh"

passed=0
failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

for f in "$HOOK" "$SEAT1" "$SEAT2" "$NOTIFY_SH"; do
  if [ ! -f "$f" ]; then
    bad "스크립트" "$f 가 없다"
    printf 'test-active-notify-dismiss: %s passed, %s failed\n' "$passed" "$failed"
    exit 1
  fi
done

JQ=$(command -v jq 2>/dev/null || true)
if [ -z "$JQ" ]; then
  echo "SKIP: jq not installed — the hook parses JSON and nothing can be driven without it"
  echo "test-active-notify-dismiss: 0 passed, 0 failed"
  exit 0
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-return-dismiss.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# The attention spool root is a path under the work directory that is never
# created, so the attention tap writes nothing from this suite and never
# reaches the account spool.
export CC_CMDS_ATTENTION_ROOT="$WORK/attention-root-absent"

BIN="$WORK/bin"          # stateful notifier stub + jq
BIN_NO_JQ="$WORK/bin-nj" # notifier stub + bash only — the WHOLE PATH of the no-jq case
BIN_JQ_ONLY="$WORK/bin-jq" # jq only — with /usr/bin:/bin, the PATH without terminal-notifier
HOME_DIR="$WORK/home"
SPOOL="$WORK/attention-root"  # created only by the marker cases
mkdir -p "$BIN" "$BIN_NO_JQ" "$BIN_JQ_ONLY" "$HOME_DIR"
NC_STATE="$WORK/nc.table"
NC_LOG="$WORK/nc.log"
TMPD="$WORK/tmp"         # the TMPDIR every hook and helper sees
STATE_DIR="$TMPD/cc-cmds-session-return"
FLAG_DIR="$TMPD/cc-cmds-active-notify"
ERR="$WORK/hook.err"
OUTF="$WORK/hook.out"

cat > "$BIN/terminal-notifier" <<'STUB'
#!/usr/bin/env bash
argv="$*"
lock="$NC_STATE.lock"
# Every holder releases the lock in its EXIT trap, so the wait has no count of
# its own; a holder that never lets go shows as the suite's wait on its rows.
while ! mkdir "$lock" 2>/dev/null; do
  sleep 0.01
done
# The call is logged only after the table change is complete, still inside the
# lock, so a waiter that sees the log line reads the finished table.
trap 'printf "%s\n" "$argv" >> "$NC_LOG"; rmdir "$lock" 2>/dev/null' EXIT
group=''; has_group=0; title=''; msg=''; remove=''; list=''
while [ $# -gt 0 ]; do
  case "$1" in
    -group)   group="${2:-}"; has_group=1; shift 2 ;;
    -title)   title="${2:-}"; shift 2 ;;
    -message) msg="${2:-}"; shift 2 ;;
    -remove)  remove="${2:-}"; shift 2 ;;
    -list)    list="${2:-}"; shift 2 ;;
    *)        shift ;;
  esac
done
touch "$NC_STATE"
if [ -n "$list" ]; then
  printf 'GroupID\tTitle\tSubtitle\tMessage\tDelivered At\n'
  if [ "$list" = "ALL" ]; then
    cat "$NC_STATE"
  else
    awk -F'\t' -v g="$list" '$1 == g' "$NC_STATE"
  fi
  exit 0
fi
if [ -n "$remove" ]; then
  awk -F'\t' -v g="$remove" '$1 != g' "$NC_STATE" > "$NC_STATE.tmp"
  mv "$NC_STATE.tmp" "$NC_STATE"
  exit 0
fi
if [ "$has_group" = 1 ]; then
  awk -F'\t' -v g="$group" '$1 != g' "$NC_STATE" > "$NC_STATE.tmp"
  mv "$NC_STATE.tmp" "$NC_STATE"
fi
printf '%s\t%s\t\t%s\t2026-10-09 00:00:00 +0000\n' "$group" "$title" "$msg" >> "$NC_STATE"
exit 0
STUB
chmod +x "$BIN/terminal-notifier"
cp "$BIN/terminal-notifier" "$BIN_NO_JQ/terminal-notifier"
ln -s "$JQ" "$BIN/jq"
ln -s "$JQ" "$BIN_JQ_ONLY/jq"
BASH_BIN=$(command -v bash 2>/dev/null || true)
ln -s "$BASH_BIN" "$BIN_NO_JQ/bash"

# `jq` lives in /usr/bin on the hosts this runs on, so a PATH that merely puts a
# directory in front still finds it. The no-jq PATH is the whole PATH.
PATH_FULL="$BIN:/usr/bin:/bin"
PATH_NO_JQ="$BIN_NO_JQ"

# The base environment of every process this suite starts. Values the outer
# shell might carry are removed so they cannot decide a result.
base_env() {
  env -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID -u CC_PIPELINE_SHIFT_ID \
      -u CC_PIPELINE_REENTRY \
      -u CC_CMDS_SESSION_NOTIFY -u CC_CMDS_SESSION_DISMISS -u CC_CMDS_AUTOPILOT_NOTIFY \
      -u RUN_ID -u RUN_DIR -u CC_NOTIFY_REPO -u TMUX -u TMUX_PANE -u CLAUDE_CODE_SESSION_ID \
      PATH="$PATH_FULL" HOME="$HOME_DIR" \
      CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" \
      CC_CMDS_NOTIFY_PATH_DISABLE_PREPEND=1 \
      CC_CMDS_NOTIFY_HOST_OS=Darwin \
      CC_CMDS_NOTIFY_DISMISS_SYNC=1 \
      TMPDIR="$TMPD" NC_STATE="$NC_STATE" NC_LOG="$NC_LOG" \
      "$@"
}

# ---------------------------------------------------------------------------
# Payloads
# ---------------------------------------------------------------------------
ups() {  # ups <sid> <prompt> [prompt_id]
  jq -cn --arg s "$1" --arg p "$2" --arg id "${3:-pid-1}" \
    '{session_id:$s,transcript_path:"/t.jsonl",cwd:"/",prompt_id:$id,permission_mode:"default",hook_event_name:"UserPromptSubmit",prompt:$p}'
}
crons() {  # crons <text>... — the observed session_crons entry shape
  jq -cn '$ARGS.positional | map({id:"a26dab58",schedule:"*/1 * * * *",recurring:true,prompt:.})' --args "$@"
}
stop_with() {  # stop_with <sid> <session_crons JSON>
  jq -cn --arg s "$1" --argjson c "$2" \
    '{session_id:$s,hook_event_name:"Stop",stop_hook_active:false,last_assistant_message:"done",session_crons:$c}'
}
stop_nokey() {
  jq -cn --arg s "$1" '{session_id:$s,hook_event_name:"Stop",stop_hook_active:false,last_assistant_message:"done"}'
}
aq() {  # aq <sid> <answer> [agent_id]
  jq -cn --arg s "$1" --arg a "$2" --arg ag "${3:-}" \
    '{session_id:$s,hook_event_name:"PostToolUse",tool_name:"AskUserQuestion",tool_use_id:"tu1",
      tool_input:{questions:[{header:"H",question:"Q?"}]},tool_response:{answers:{"Q?":$a}}}
     + (if $ag == "" then {} else {agent_id:$ag} end)'
}

# ---------------------------------------------------------------------------
# Running the hook
# ---------------------------------------------------------------------------
u1_checked=0
hook_run() {  # hook_run <payload> [VAR=value]...
  printf '%s' "$1" > "$WORK/payload.json"; shift
  : > "$ERR"; : > "$OUTF"
  base_env "$@" bash "$HOOK" < "$WORK/payload.json" > "$OUTF" 2> "$ERR"
  local rc=$? ob eb
  ob=$(wc -c < "$OUTF" | tr -d ' ')
  eb=$(wc -c < "$ERR" | tr -d ' ')
  u1_checked=$((u1_checked + 1))
  if [ "$rc" != "0" ] || [ "$ob" != "0" ] || [ "$eb" != "0" ]; then
    bad "U1 ($CASE)" "rc=$rc stdout=${ob}B stderr=${eb}B: $(tr '\n' ' ' < "$ERR")"
  fi
}

# ---------------------------------------------------------------------------
# Seeding
# ---------------------------------------------------------------------------
an() {  # an <sid> <notify.sh args...>
  local sid="$1"; shift
  base_env CLAUDE_CODE_SESSION_ID="$sid" bash "$NOTIFY_SH" "$@" >/dev/null 2>&1
}
set_armed_at() {  # rewrite the flag's armed_at so the next fire gets its own group
  local f="$FLAG_DIR/pending-$1.flag"
  sed -E "s/\"armed_at\":[0-9]+/\"armed_at\":$2/" "$f" > "$f.tmp" && mv "$f.tmp" "$f"
}
nc_raw() { base_env terminal-notifier "$@" >/dev/null 2>&1; }
row_count() { awk -F'\t' -v g="$1" '$1 == g' "$NC_STATE" 2>/dev/null | grep -c . || true; }
row_present() { [ "$(row_count "$1")" -ge 1 ]; }
row_absent()  { [ "$(row_count "$1")" = "0" ]; }
wait_row() {  # wait_row <group> — the seats fire detached
  wait_until row_present "$1"
}
wait_row_gone() {
  wait_until row_absent "$1"
}
nc_logged() { grep -q -- "$1" "$NC_LOG" 2>/dev/null; }
quiet_window() { sleep 0.5; }

seat1_fire() {
  printf '%s' "{\"session_id\":\"$1\",\"tool_name\":\"AskUserQuestion\",\"tool_input\":{\"questions\":[{\"header\":\"H\",\"question\":\"Q?\"}]}}" \
    | base_env bash "$SEAT1" >/dev/null 2>&1
  wait_row "cc-cmds-session-$1"
}

reset_state() { rm -rf "$STATE_DIR"; }

seed() {
  rm -rf "$FLAG_DIR"
  : > "$NC_STATE"; : > "$NC_LOG"
  local s
  for s in abc abc-x; do
    an "$s" arm "r" "c" single --count=1
    an "$s" fire-now "w" "single"
    an "$s" arm "r" "c" single --count=3
    set_armed_at "$s" 1000
    an "$s" fire-now "w" "count"
    an "$s" arm "r" "c" repeat
    set_armed_at "$s" 2000
    an "$s" fire-now "w" "repeat"
    seat1_fire "$s"
  done
  nc_raw -title "cc-cmds 알림 테스트" -message bypass -group cc-cmds-active-notify
  nc_raw -title "cc-cmds usage" -message nogroup
  nc_raw -title "cc-cmds 런" -message run -group cc-cmds-autopilot-r1
  nc_raw -title "cc-cmds 피드" -message feed -group cc-cmds-autopilot-r1-feed
  : > "$NC_LOG"
  SEED_TABLE=$(cat "$NC_STATE")
  SEED_OTHERS=$(others)
  SEED_FLAGS=$(flag_sums)
  SEED_A_AT=$(a_at_rows)
}

# Rows that are not session A's.
others() {
  awk -F'\t' '!($1 == "cc-cmds-active-notify-abc" || index($1, "cc-cmds-active-notify-abc@") == 1 || $1 == "cc-cmds-session-abc")' "$NC_STATE"
}
a_rows() {
  awk -F'\t' '$1 == "cc-cmds-active-notify-abc" || index($1, "cc-cmds-active-notify-abc@") == 1 || $1 == "cc-cmds-session-abc"' "$NC_STATE" | grep -c . || true
}
a_at_rows() {
  awk -F'\t' 'index($1, "cc-cmds-active-notify-abc@") == 1' "$NC_STATE" | grep -c . || true
}
flag_sums() { cksum "$FLAG_DIR/pending-abc.flag" "$FLAG_DIR/pending-abc-x.flag" 2>/dev/null; }
touch_lines() { grep -cE '^-(list|remove)( |$)' "$NC_LOG" 2>/dev/null || true; }

# U2 and U3, the assertions every case shares.
assert_u2() { check "U2 ($CASE) 두 세션의 ARM 플래그가 그대로다" "$(flag_sums)" "$SEED_FLAGS"; }
assert_u3() { check "U3 ($CASE) A 가 아닌 행이 바이트 단위로 같다" "$(others)" "$SEED_OTHERS"; }

expect_dismiss_a() {  # A is dismissed, nothing else changed
  wait_row_gone "cc-cmds-session-abc"
  check "$CASE — A 를 닫는다" "$(a_rows)" "0"
  assert_u2; assert_u3
}
expect_nothing() {  # the table is unchanged and the stub saw no -list/-remove
  quiet_window
  check "$CASE — 아무것도 닫지 않는다(표)" "$(cat "$NC_STATE")" "$SEED_TABLE"
  check "$CASE — 아무것도 닫지 않는다(-list·-remove 호출 없음)" "$(touch_lines)" "0"
  assert_u2; assert_u3
}
state_file() { printf '%s/%s.crons' "$STATE_DIR" "$1"; }
state_sum() { cksum "$(state_file "$1")" 2>/dev/null || printf 'absent'; }

# ---------------------------------------------------------------------------
# The seed itself is checked once: the cases below are only as good as the
# table they start from.
# ---------------------------------------------------------------------------
CASE=seed; reset_state; seed
check "씨 — A 의 단일 자리 행" "$(row_count cc-cmds-active-notify-abc)" "1"
check "씨 — A 의 세션 자리 행" "$(row_count cc-cmds-session-abc)" "1"
if [ "${SEED_A_AT:-0}" -ge 2 ]; then ok "씨 — A 의 @ 행이 둘 이상 ($SEED_A_AT)"; else bad "씨 — A 의 @ 행" "got ${SEED_A_AT:-0}"; fi
check "씨 — B 의 단일 자리 행" "$(row_count cc-cmds-active-notify-abc-x)" "1"
check "씨 — B 의 세션 자리 행" "$(row_count cc-cmds-session-abc-x)" "1"
check "씨 — 우회 행" "$(row_count cc-cmds-active-notify)" "1"
check "씨 — 그룹 없는 행" "$(row_count '')" "1"
check "씨 — autopilot 행 둘" "$(( $(row_count cc-cmds-autopilot-r1) + $(row_count cc-cmds-autopilot-r1-feed) ))" "2"

# ---------------------------------------------------------------------------
# 1–8 — a return dismisses A
# ---------------------------------------------------------------------------
CASE=1; reset_state; seed
hook_run "$(ups abc 'plain typed text')"
expect_dismiss_a
check "1 — 스텁이 -list ALL 을 한 번 받았다" "$(grep -c '^-list ALL$' "$NC_LOG" || true)" "1"

CASE=2; reset_state; seed
hook_run "$(aq abc 'Red' a55d2d70c84f09ea2)"
expect_dismiss_a

CASE=3; reset_state; seed
hook_run "$(aq abc 'Red')"
expect_dismiss_a

CASE=4; reset_state; seed
hook_run "$(ups abc 'plain typed text')" CC_CMDS_SESSION_DISMISS=maybe
expect_dismiss_a

CASE=5; reset_state; seed
hook_run "$(ups abc 'hello <b>')"
expect_dismiss_a

CASE=6; reset_state; seed
hook_run "$(ups abc '<= 3 items please')"
expect_dismiss_a

CASE=7; reset_state; seed
hook_run "$(ups abc "$(printf 'hi\n<task-notification>')")"
expect_dismiss_a

CASE=8a; reset_state; seed
hook_run "$(ups abc 'first message' same-id)"
expect_dismiss_a
CASE=8b; seed
hook_run "$(ups abc 'second message' same-id)"
expect_dismiss_a

# ---------------------------------------------------------------------------
# 9–15 — envelopes and the paste exception
# ---------------------------------------------------------------------------
CASE=9; reset_state; seed
printf '%s' '{"session_id":"abc","last_assistant_message":"본문 한 줄.\n**cc-cmds 차례 넘김**: 이유"}' \
  | base_env bash "$SEAT2" >/dev/null 2>&1
wait_until nc_logged '-group cc-cmds-session-abc'
check "9 — 좌석 2 가 세션 자리를 다시 띄웠다" "$(row_count cc-cmds-session-abc)" "1"
SEED_TABLE=$(cat "$NC_STATE"); : > "$NC_LOG"
hook_run "$(ups abc "$(printf '<task-notification>\n<task-id>x</task-id>\n<tool-use-id>y</tool-use-id>')")"
expect_nothing
check "9 — 방금 띄운 세션 행이 남는다" "$(row_count cc-cmds-session-abc)" "1"

CASE=10; reset_state; seed
hook_run "$(ups abc '  <some-new-tag attr="1">x')"
expect_nothing

CASE=11; reset_state; seed
hook_run "$(ups abc "$(printf '<cross-session-message from="abc123">\nX-MARKER-1')")"
expect_nothing

CASE=12; reset_state; seed
hook_run "$(ups abc '<br/> tags everywhere')"
expect_nothing

CASE=13a; reset_state; seed
hook_run "$(ups abc "$(printf '<pasted_content id="1">\nlog line\n</pasted_content id="1">\nwhy?')")"
expect_dismiss_a
CASE=13b; seed
hook_run "$(ups abc "$(printf '  <pasted_content id="1">\nlog line\n</pasted_content id="1">\nwhy?')")"
expect_dismiss_a

CASE=14; reset_state; seed
hook_run "$(ups abc '<pasted_contentx>y')"
expect_nothing

CASE=15; reset_state; seed
hook_run "$(ups abc "$(printf 'please read\n<pasted_content id="1">\nlog line\n</pasted_content id="1">')")"
expect_dismiss_a

# 15r — a remote instruction the remote reply mode submitted: its first line is
# the remote input mark, and nobody came back.
CASE=15ra; reset_state; seed
hook_run "$(ups abc "$(printf '[cc-cmds 원격 입력] 발신=app:dk-7f3a91\n\n시험을 다시 돌려 주세요.')")"
expect_nothing
CASE=15rb; reset_state; seed
hook_run "$(ups abc '[cc-cmds 원격 입력] 발신=tg:123456789')"
expect_nothing
# The mark further down, a sender outside the grammar, or more on the mark's
# line is the person typing.
CASE=15rc; reset_state; seed
hook_run "$(ups abc "$(printf '손으로 쓴 글\n[cc-cmds 원격 입력] 발신=app:dk-7f3a91')")"
expect_dismiss_a
CASE=15rd; reset_state; seed
hook_run "$(ups abc "$(printf '[cc-cmds 원격 입력] 발신=bad sender\n\n지시')")"
expect_dismiss_a
CASE=15re; reset_state; seed
hook_run "$(ups abc "$(printf ' [cc-cmds 원격 입력] 발신=app:dk-7f3a91\n\n지시')")"
expect_dismiss_a

# ---------------------------------------------------------------------------
# 16–29 — the scheduled-task record
# ---------------------------------------------------------------------------
LOOP_TEXT='reply with the single word LOOPED and use no tools'

CASE=16; reset_state; seed
hook_run "$(stop_with abc "$(crons "$LOOP_TEXT")")"
expect_nothing
check "16 — 상태 파일이 JSON 배열이다" "$(jq -c . "$(state_file abc)" 2>/dev/null)" "$(jq -cn --arg t "$LOOP_TEXT" '[$t]')"

CASE=17
sum_before=$(state_sum abc)
hook_run "$(ups abc "$LOOP_TEXT")"
expect_nothing
check "17 — 읽는 쪽은 상태 파일을 쓰지 않는다" "$(state_sum abc)" "$sum_before"

CASE=18
hook_run "$(ups abc 'hello')"
expect_dismiss_a

CASE=19; seed
hook_run "$(ups abc "$LOOP_TEXT")"
expect_nothing

CASE=20; reset_state; seed
WAKE='WAKEPROBE-2 say the single word WOKE and use no tools'
hook_run "$(stop_with abc "$(jq -cn --arg t "$WAKE" '[{id:"bd62bd27",schedule:"47 22 * * *",recurring:false,prompt:$t}]')")"
hook_run "$(ups abc "$WAKE")"
expect_nothing
hook_run "$(stop_with abc '[]')"
check "20 — 빈 session_crons 의 Stop 뒤 상태 파일이 없다" "$(state_sum abc)" "absent"
hook_run "$(ups abc "$WAKE")"
expect_dismiss_a

CASE=21; reset_state; seed
MULTI=$(printf 'line one\nline two\twith tab "quoted"')
hook_run "$(stop_with abc "$(crons "$MULTI")")"
hook_run "$(ups abc "$MULTI")"
expect_nothing

CASE=22
hook_run "$(ups abc 'line one')"
expect_dismiss_a

CASE=23; reset_state; seed
hook_run "$(stop_with abc "$(crons '/babysit-prs check open PRs')")"
hook_run "$(ups abc '/babysit-prs check open PRs')"
expect_nothing
hook_run "$(ups abc '/loop 1m something else')"
expect_dismiss_a

HEAD='please check the deploy pipeline and report the status of every stage'
CASE=24; reset_state; seed
hook_run "$(stop_with abc "$(crons "$HEAD … [+57 chars]")")"
hook_run "$(ups abc "$HEAD in full detail, then summarise the failures for the team")"
expect_nothing

CASE=25; reset_state; seed
hook_run "$(stop_with abc "$(crons "$HEAD... [+57 chars]")")"
hook_run "$(ups abc "$HEAD in full detail, then summarise the failures for the team")"
expect_nothing

CASE=26; reset_state; seed
hook_run "$(stop_with abc "$(crons "$HEAD … [+57 chars]")")"
hook_run "$(ups abc "and now $HEAD")"
expect_dismiss_a

CASE=27a; reset_state; seed
hook_run "$(stop_with abc "$(crons "$LOOP_TEXT")")"
sum_before=$(state_sum abc)
hook_run "$(stop_nokey abc)"
check "27 — 키 없는 Stop 은 상태 파일을 그대로 둔다" "$(state_sum abc)" "$sum_before"
CASE=27b; reset_state
hook_run "$(stop_nokey abc)"
check "27 — 파일이 없을 때 키 없는 Stop 은 파일을 만들지 않는다" "$(state_sum abc)" "absent"
hook_run "$(ups abc 'plain typed text')"
expect_dismiss_a

T_TEXT='every minute check the queue and use no tools'
CASE=28; reset_state; seed
hook_run "$(stop_with abc-x "$(crons "$T_TEXT")")"
b_sum=$(state_sum abc-x)
hook_run "$(ups abc "$T_TEXT")"
expect_dismiss_a
check "28 — B 의 상태 파일이 그대로다" "$(state_sum abc-x)" "$b_sum"

CASE=29; seed
hook_run "$(ups abc-x "$T_TEXT")"
expect_nothing

# ---------------------------------------------------------------------------
# 30–37 — the switch and the stage gate stop both recording and dismissing
# ---------------------------------------------------------------------------
n=30
for v in 0 off false no OFF; do
  CASE="$n(CC_CMDS_SESSION_DISMISS=$v)"; reset_state; seed
  hook_run "$(stop_with abc "$(crons "$LOOP_TEXT")")" CC_CMDS_SESSION_DISMISS="$v"
  check "$CASE — 상태 파일이 생기지 않는다" "$(state_sum abc)" "absent"
  hook_run "$(ups abc 'plain typed text')" CC_CMDS_SESSION_DISMISS="$v"
  hook_run "$(aq abc 'Red' a1)" CC_CMDS_SESSION_DISMISS="$v"
  expect_nothing
  n=$((n + 1))
done

n=35
for var in CC_PIPELINE_SEGMENT CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID; do
  CASE="$n($var)"; reset_state; seed
  hook_run "$(stop_with abc "$(crons "$LOOP_TEXT")")" "$var=x"
  check "$CASE — 상태 파일이 생기지 않는다" "$(state_sum abc)" "absent"
  hook_run "$(ups abc 'plain typed text')" "$var=x"
  hook_run "$(aq abc 'Red' a1)" "$var=x"
  expect_nothing
  n=$((n + 1))
done

# ---------------------------------------------------------------------------
# 38–41 — errors and other events
# ---------------------------------------------------------------------------
CASE=38; reset_state; seed
for sid_json in '"session_id":"",' ''; do
  hook_run "{${sid_json}\"hook_event_name\":\"Stop\",\"session_crons\":[{\"prompt\":\"T\"}]}"
  hook_run "{${sid_json}\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"plain\"}"
  hook_run "{${sid_json}\"hook_event_name\":\"PostToolUse\",\"tool_name\":\"AskUserQuestion\"}"
done
check "38 — 상태 디렉터리가 생기지 않는다" "$([ -e "$STATE_DIR" ] && echo present || echo absent)" "absent"
expect_nothing

CASE=39; reset_state; seed
hook_run "$(stop_with abc "$(crons "$LOOP_TEXT")")" PATH="$PATH_NO_JQ"
hook_run "$(ups abc 'plain typed text')" PATH="$PATH_NO_JQ"
hook_run "$(aq abc 'Red')" PATH="$PATH_NO_JQ"
check "39 — jq 가 없으면 상태 파일이 없다" "$(state_sum abc)" "absent"
expect_nothing

CASE=40; reset_state; seed
hook_run 'not json'
hook_run '{"session_id":"abc","hook_event_name":"Stop","session_crons":[{"prompt":"T"}'
hook_run '{"session_id":"abc","hook_event_name":"UserPromptSubmit","prompt":"plain'
hook_run '{"session_id":"abc","hook_event_name":"PostToolUse","tool_name":"AskUserQuestion",'
check "40 — 깨진 페이로드에 상태 파일이 없다" "$(state_sum abc)" "absent"
expect_nothing

CASE=41; reset_state; seed
hook_run '{"session_id":"abc","hook_event_name":"SessionStart","source":"startup"}'
hook_run '{"session_id":"abc","hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"}}'
hook_run '{"session_id":"abc","hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{}}'
hook_run "$(jq -cn --argjson c "$(crons "$LOOP_TEXT")" '{session_id:"abc",hook_event_name:"SubagentStop",agent_id:"a1",session_crons:$c}')"
check "41 — 다른 이벤트는 상태 파일을 쓰지 않는다" "$(state_sum abc)" "absent"
expect_nothing

# ---------------------------------------------------------------------------
# 42–47
# ---------------------------------------------------------------------------
CASE=42; reset_state; seed
P42=$(jq -cn --argjson c "$(crons "$LOOP_TEXT")" '{session_id:"abc",hook_event_name:"Stop",stop_hook_active:false,last_assistant_message:"본문 한 줄.\n**cc-cmds 차례 넘김**: 이유",session_crons:$c}')
printf '%s' "$P42" | base_env bash "$SEAT2" >/dev/null 2>&1
hook_run "$P42"
wait_until nc_logged '-group cc-cmds-session-abc'
check "42 — 좌석 2 가 오늘처럼 세션 자리를 띄운다" "$(grep -c -- '-group cc-cmds-session-abc' "$NC_LOG" || true)" "1"
check "42 — 상태 파일도 쓰인다" "$(jq -c . "$(state_file abc)" 2>/dev/null)" "$(jq -cn --arg t "$LOOP_TEXT" '[$t]')"
check "42 — 귀환 닫기 훅은 아무것도 지우지 않았다" "$(touch_lines)" "0"
assert_u2; assert_u3

CASE=43; reset_state; seed
hook_run "$(stop_with abc "$(crons "$T_TEXT")")"
hook_run "$(aq abc "$T_TEXT")"
expect_dismiss_a

CASE=44; reset_state; seed
hook_run "$(stop_with abc '[{"id":"x"},{"id":"y","prompt":5},{"id":"z","prompt":"T"}]')"
check "44 — 문자열이 아닌 prompt 는 버린다" "$(jq -c . "$(state_file abc)" 2>/dev/null)" '["T"]'
expect_nothing

CASE=45; reset_state; seed
EVIL='../x/y..'
hook_run "$(stop_with "$EVIL" "$(crons "$T_TEXT")")"
check "45 — 상태 파일이 cc-cmds-session-return/ 안에 있다" \
  "$(find "$TMPD" -name '*.crons' | sed "s#^$STATE_DIR/##")" ".._x_y...crons"
hook_run "$(ups "$EVIL" "$T_TEXT")"
expect_nothing

CASE=46; reset_state; seed
hook_run "$(ups abc 'plain typed text')"
expect_dismiss_a
check "46 — autopilot 두 행이 바이트 단위로 같다" \
  "$(awk -F'\t' 'index($1, "cc-cmds-autopilot-") == 1' "$NC_STATE")" \
  "$(printf '%s\n' "$SEED_TABLE" | awk -F'\t' 'index($1, "cc-cmds-autopilot-") == 1')"

CASE=47; reset_state; seed
hook_run "$(ups abc 'plain typed text')" CC_CMDS_SESSION_NOTIFY=0
quiet_window
check "47 — A 의 active-notify 행이 사라진다" \
  "$(awk -F'\t' '$1 == "cc-cmds-active-notify-abc" || index($1, "cc-cmds-active-notify-abc@") == 1' "$NC_STATE" | grep -c . || true)" "0"
check "47 — 세션 자리 -remove 가 없다" "$(grep -c '^-remove cc-cmds-session-abc$' "$NC_LOG" || true)" "0"
check "47 — 세션 행이 남는다" "$(row_count cc-cmds-session-abc)" "1"
assert_u2; assert_u3

# ---------------------------------------------------------------------------
# notify.sh dismiss on its own: no terminal-notifier, or not Darwin, is a quiet 0.
# ---------------------------------------------------------------------------
CASE=dismiss-gates; reset_state; seed
out=$(base_env CC_CMDS_NOTIFY_HOST_OS=Linux bash "$NOTIFY_SH" dismiss abc 2>&1); rc=$?
check "dismiss — Darwin 이 아니면 조용히 0" "$rc:$out:$(touch_lines)" "0::0"
out=$(base_env PATH="/usr/bin:/bin" bash "$NOTIFY_SH" dismiss abc 2>&1); rc=$?
check "dismiss — terminal-notifier 가 없으면 조용히 0" "$rc:$out:$(touch_lines)" "0::0"

# ---------------------------------------------------------------------------
# Handled markers in the attention spool
# ---------------------------------------------------------------------------
reset_spool() { rm -rf "$SPOOL"; mkdir -p "$SPOOL"; }
# The active-notify markers with cause `return`, one "<slot> <prefix>" line each.
an_markers() {
  local f
  { find "$SPOOL/handled" -maxdepth 1 -type f -name '*.json' 2>/dev/null || true; } \
    | while IFS= read -r f; do
        jq -r 'select(.cause == "return" and (.slot | startswith("cc-cmds-active-notify-")))
               | "\(.slot) \(.prefix)"' "$f"
      done | LC_ALL=C sort
}
WANT_A_MARKERS=$(printf '%s\n' 'cc-cmds-active-notify-abc false' 'cc-cmds-active-notify-abc@ true')

CASE=marker-return; reset_state; seed; reset_spool
hook_run "$(ups abc 'plain typed text')" CC_CMDS_ATTENTION_ROOT="$SPOOL"
expect_dismiss_a
check "$CASE — A 의 닫힘 표지 한 쌍" "$(an_markers)" "$WANT_A_MARKERS"

CASE=marker-linux; reset_state; seed; reset_spool
out=$(base_env CC_CMDS_ATTENTION_ROOT="$SPOOL" CC_CMDS_NOTIFY_HOST_OS=Linux bash "$NOTIFY_SH" dismiss abc 2>&1); rc=$?
check "$CASE — 조용히 0, 배너는 건드리지 않는다" "$rc:$out:$(touch_lines)" "0::0"
check "$CASE — Darwin 이 아니어도 표지 한 쌍" "$(an_markers)" "$WANT_A_MARKERS"

CASE=marker-no-tool; reset_state; seed; reset_spool
out=$(base_env CC_CMDS_ATTENTION_ROOT="$SPOOL" PATH="$BIN_JQ_ONLY:/usr/bin:/bin" bash "$NOTIFY_SH" dismiss abc 2>&1); rc=$?
check "$CASE — 조용히 0, 배너는 건드리지 않는다" "$rc:$out:$(touch_lines)" "0::0"
check "$CASE — terminal-notifier 가 없어도 표지 한 쌍" "$(an_markers)" "$WANT_A_MARKERS"

CASE=marker-switch-off; reset_state; seed; reset_spool
hook_run "$(ups abc 'plain typed text')" CC_CMDS_ATTENTION_ROOT="$SPOOL" CC_CMDS_SESSION_DISMISS=0
expect_nothing
check "$CASE — 표지가 없다" "$(an_markers)" ""

for var in CC_PIPELINE_SEGMENT CC_PIPELINE_STAGE_ID CC_PIPELINE_SHIFT_ID CC_PIPELINE_REENTRY; do
  CASE="marker-stage($var)"; reset_state; seed; reset_spool
  hook_run "$(ups abc 'plain typed text')" CC_CMDS_ATTENTION_ROOT="$SPOOL" "$var=x"
  expect_nothing
  check "$CASE — 표지가 없다" "$(an_markers)" ""
done

# ---------------------------------------------------------------------------
# An answer to a run's approval the seat asked takes it off the run's list
#
# The session index names run R-DM, which announced the approval and whose
# waiting list `notify.run-wait` holds it as `물음` — the question hook raised
# the dialog's banner in the run's one waiting slot. The answer takes the line
# off the list; with nothing left the slot comes down with a handled marker of
# cause `return`, besides the session's own dismissal. With another item still
# waiting the run banner goes up again in the same slot. An approval that is not
# on the list changes nothing in the slot.
# ---------------------------------------------------------------------------
DM_XDG="$WORK/xdg"
DM_RD="$DM_XDG/cc-cmds/run/R-DM"
DM_GROUP="cc-cmds-autopilot-R-DM-답"
mkdir -p "$DM_RD" "$DM_XDG/cc-cmds/session"
printf '%s\n' act-1a2b3c4d act-2a2b3c4d > "$DM_RD/watch.announced-approvals"
printf '%s\n' R-DM > "$DM_XDG/cc-cmds/session/abc"
dm_list() {  # dm_list <line>… — lay the run's waiting list down, one line each
  rm -rf "$DM_RD/notify.run-wait" "$DM_RD/notify.run-wait.lock" "$DM_RD/notify.rang"
  printf '%s\n' "$@" > "$DM_RD/notify.run-wait"
}
dm_keys() {  # the waiting list's keys and states, space-joined
  awk -F '\t' 'NF > 0 { printf "%s%s:%s", s, $1, $2; s = " " }' "$DM_RD/notify.run-wait" 2>/dev/null || true
}
dm_aq() {  # dm_aq <approval id>
  jq -cn --arg q "승인 $1 — 진행할까요?" \
    '{session_id:"abc",hook_event_name:"PostToolUse",tool_name:"AskUserQuestion",tool_use_id:"tu1",
      tool_input:{questions:[{header:"승인",question:$q}]},tool_response:{answers:{($q):"승인"}}}'
}
approval_markers() {  # approval_markers <slot> — the handled causes on that slot
  local f
  { find "$SPOOL/handled" -maxdepth 1 -type f -name '*.json' 2>/dev/null || true; } \
    | while IFS= read -r f; do
        jq -r --arg s "$1" 'select(.slot == $s) | .cause' "$f"
      done | LC_ALL=C sort -u
}

CASE=approval-return; reset_state; seed; reset_spool
dm_list "act-1a2b3c4d	물음	승인 act-1a2b3c4d — 진행할까요?"
nc_raw -title "cc-cmds · 답하세요" -message appr -group "$DM_GROUP"
hook_run "$(dm_aq act-1a2b3c4d)" XDG_STATE_HOME="$DM_XDG" CC_CMDS_ATTENTION_ROOT="$SPOOL"
wait_row_gone "$DM_GROUP"
check "$CASE — 런의 대기 칸 배너를 걷는다" "$(row_count "$DM_GROUP")" "0"
check "$CASE — 런 칸에 return 처리 표지" "$(approval_markers "$DM_GROUP")" "return"
check "$CASE — 대기 목록이 비어 파일이 없다" "$([ -e "$DM_RD/notify.run-wait" ] && echo 있음 || echo 없음)" "없음"
expect_dismiss_a

CASE=approval-return-others-wait; reset_state; seed; reset_spool
dm_list "act-1a2b3c4d	물음	승인 act-1a2b3c4d — 진행할까요?" "act-2a2b3c4d	대기	둘째 승인"
nc_raw -title "cc-cmds · 답하세요" -message appr -group "$DM_GROUP"
hook_run "$(dm_aq act-1a2b3c4d)" XDG_STATE_HOME="$DM_XDG" CC_CMDS_ATTENTION_ROOT="$SPOOL"
wait_row_gone "cc-cmds-session-abc"
wait_until nc_logged '런이 사람을 기다립니다'
check "$CASE — 답한 승인만 목록에서 빠진다" "$(dm_keys)" "act-2a2b3c4d:대기"
check "$CASE — 런 칸에 런 배너가 다시 하나 뜬다" \
  "$(row_count "$DM_GROUP")/$(awk -F'\t' -v g="$DM_GROUP" '$1 == g { print $4 }' "$NC_STATE")" \
  "1/런이 사람을 기다립니다 — 대기 1건 · 「둘째 승인」"
check "$CASE — 대화 배너의 원격 사건은 return 으로, 그 앞 사건은 clear 로 닫힌다" \
  "$(approval_markers "$DM_GROUP" | tr '\n' ' ')" "clear return "

CASE=approval-not-listed; reset_state; seed; reset_spool
dm_list "act-1a2b3c4d	대기	첫 승인"
nc_raw -title "cc-cmds · 답할 것이 생겼습니다" -message appr -group "$DM_GROUP"
hook_run "$(dm_aq act-2a2b3c4d)" XDG_STATE_HOME="$DM_XDG" CC_CMDS_ATTENTION_ROOT="$SPOOL"
wait_row_gone "cc-cmds-session-abc"
check "$CASE — 목록에 없는 승인의 답은 런 칸 배너를 남긴다" "$(row_count "$DM_GROUP")" "1"
check "$CASE — 그 칸에 표지가 없다" "$(approval_markers "$DM_GROUP")" ""
check "$CASE — 목록은 그대로다" "$(dm_keys)" "act-1a2b3c4d:대기"

# The question form mod hands the hook a PostToolUse-shaped input when a form's
# answer is delivered. With that tool name the hook closes the approval slot
# only: the session's own banner and the active-notify banners stay, because the
# answer message's own prompt return closes those.
dm_qf() {  # dm_qf <approval id>
  jq -cn --arg q "승인 $1 — 진행할까요?" --arg h "$1" \
    '{session_id:"abc",hook_event_name:"PostToolUse",tool_name:"mcp__cc-cmds__question_form",
      tool_input:{questions:[{header:$h,question:$q}]}}'
}
CASE=approval-question-form; reset_state; seed; reset_spool
dm_list "act-1a2b3c4d	물음	승인 act-1a2b3c4d — 진행할까요?"
nc_raw -title "cc-cmds · 답하세요" -message appr -group "$DM_GROUP"
hook_run "$(dm_qf act-1a2b3c4d)" XDG_STATE_HOME="$DM_XDG" CC_CMDS_ATTENTION_ROOT="$SPOOL"
wait_row_gone "$DM_GROUP"
check "$CASE — 런의 대기 칸 배너를 걷는다" "$(row_count "$DM_GROUP")" "0"
check "$CASE — 런 칸에 return 처리 표지" "$(approval_markers "$DM_GROUP")" "return"
quiet_window
check "$CASE — 세션 칸 배너는 남는다" "$(row_count cc-cmds-session-abc)" "1"
check "$CASE — A 의 행은 씨와 같다(세션 칸·active-notify)" "$(awk -F'\t' '$1 != "'"$DM_GROUP"'"' "$NC_STATE")" "$SEED_TABLE"
check "$CASE — active-notify 닫힘 표지가 없다" "$(an_markers)" ""
assert_u2; assert_u3

check "U1 — 모든 훅 실행이 측정됐다 (0 건이면 공허하다)" "$([ "$u1_checked" -gt 0 ] && echo yes || echo no)" "yes"

printf 'test-active-notify-dismiss: %s passed, %s failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ] || exit 1
exit 0
