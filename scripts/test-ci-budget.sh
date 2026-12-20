#!/usr/bin/env bash
# Test `ci-budget.sh`: how the account's GitHub Actions jobs are counted, and how
# the queue of held pushes hands out its turns.
#
# GITHUB IS A DIRECTORY. `CC_REMOTE_GH` names a stub that answers `api <path>`
# from the file of that path under $STUB and logs every call, so a test can say
# both what was counted and whether anything was read at all. The queue tests
# write a fresh `count` file instead and never reach the stub.
#
# Usage: bash scripts/test-ci-budget.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-ci-budget-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

# shellcheck source=/dev/null
. "$ORCH/liveness.sh"
# shellcheck source=/dev/null
. "$ORCH/session-adopt.sh"
# shellcheck source=/dev/null
. "$ORCH/ci-budget.sh"

TAB=$(printf '\t')
STUB="$WORK/stub"; ST="$WORK/state"; RUNS="$WORK/runs"; CFG="$WORK/ci-budget"
export CC_CI_BUDGET_STATE_DIR="$ST" CC_CI_BUDGET_CONFIG="$CFG" CC_REMOTE_GH="$WORK/gh" STUB

cat > "$WORK/gh" <<'GH'
#!/bin/sh
# `api <path>`. $STUB/fail holds a substring of the paths that fail, $STUB/slow
# the seconds every answer takes; $STUB/answered appears once a slow one is given.
[ "$1" = api ] || exit 2
printf '%s\n' "$2" >> "$STUB/log"
if [ -f "$STUB/slow" ]; then sleep "$(cat "$STUB/slow")"; : > "$STUB/answered"; fi
if [ -f "$STUB/fail" ]; then case "$2" in *"$(cat "$STUB/fail")"*) exit 1 ;; esac; fi
f="$STUB/$(printf '%s' "$2" | tr '/?&=' '____')"
if [ -f "$f" ]; then cat "$f"; exit 0; fi
case "$2" in
  */jobs\?*) printf '{"total_count":0,"jobs":[]}' ;;
  */runs\?*) printf '{"total_count":0,"workflow_runs":[]}' ;;
  *) printf '[]' ;;
esac
GH
chmod +x "$WORK/gh"

reset() { rm -rf "$STUB" "$ST" "$RUNS"; mkdir -p "$STUB" "$ST" "$RUNS/R1" "$RUNS/R2"; printf 'repos\to/r\n' > "$CFG"; : > "$STUB/log"; }
put() { printf '%s' "$2" > "$STUB/$(printf '%s' "$1" | tr '/?&=' '____')"; }  # put <api path> <json>
calls() { wc -l < "$STUB/log" | tr -d ' '; }
run_json() { printf '{"id":%s,"head_sha":"%s","event":"%s","created_at":"%s"}' "$1" "$2" "$3" "$4"; }  # <id> <sha> <event> <created>
job() { printf '{"labels":[%s],"status":"%s","conclusion":%s}' "$1" "$2" "$3"; }  # <quoted labels> <status> <conclusion json>
runs_at() { put "repos/o/r/actions/runs?status=$1&per_page=100${4:-}" "{\"total_count\":$2,\"workflow_runs\":[$3]}"; }  # <status> <total> <runs> [&page=N]
jobs_at() { put "repos/o/r/actions/runs/$1/jobs?per_page=100${4:-}" "{\"total_count\":$2,\"jobs\":[$3]}"; }  # <run id> <total> <jobs> [&page=N]
count() { cc_ci_budget_count o | tr '\t' '/'; }

seed() {  # seed <standard> <macOS> [<head sha> seen on a pull request run]
  mkdir -p "$ST/o"
  printf '%s\t%s\t%s\n' "$(date -u +%s)" "$1" "$2" > "$ST/o/count"
  [ -z "${3:-}" ] || printf 'o/r\t%s\t1\t2026-01-01T00:00:00Z\t1\t0\t1\t0\n' "$3" >> "$ST/o/count"
}
budget() { printf 'repos\to/r\nstandard\t%s\nmacos\t%s\n' "$1" "$2" > "$CFG"; }
# decide <run> <segment> <head> <now> [<restored start>] [<dry>] — 「판정/표준/macOS/순서/시작/사유」,
# the start as seconds from $NOW.
decide() {
  cc_ci_budget_decide o "$1" "$2" "$3" "$4" o/r "$RUNS/$1" "${5:--}" "${6:-0}" \
    | awk -F'\t' -v n="$NOW" '{ s = ($7 == "-") ? "-" : $7 - n; print $1 "/" $2 "/" $3 "/" $6 "/" s "/" $8 }'
}
verdict() { decide "$@" | cut -d/ -f1,6; }
members() { cc_ci_budget_run_members "$1" "$2" | awk -F'\t' '{ printf "%s:%s:%s ", $1, $2, $4 }'; }
entries() { find "$ST/o/queue" -type f 2>/dev/null | wc -l | tr -d ' '; }

# The queue and the clock take the time as an argument, so it is a fixed one here.
# Only the age of a `count` file is read off the real clock, which `seed` stamps.
NOW=1900000000

# ---------------------------------------------------------------------------
# 1. Settings: each key falls back on its own.
# ---------------------------------------------------------------------------
reset; rm -f "$CFG"
check "1 설정 파일이 없으면 표준 20 · macOS 5 이고 레포 목록은 비어 있다" \
  "$(cc_ci_budget_config standard)/$(cc_ci_budget_config macos)/$(cc_ci_budget_config repos)" "20/5/"
printf 'standard\t40\nmacos\t다섯\n' > "$CFG"
check "1 깨진 macOS 값은 그 값만 기본으로 읽는다" "$(cc_ci_budget_config standard)/$(cc_ci_budget_config macos)" "40/5"
printf 'standard\t0\nmacos\t3\nmacos\t7\n' > "$CFG"
check "1 0 은 양의 정수가 아니고, 같은 키는 마지막 줄이 이긴다" "$(cc_ci_budget_config standard)/$(cc_ci_budget_config macos)" "20/7"
printf 'repos\to/r, 잘못, o/../x,p/q.z\n' > "$CFG"
check "1 레포 목록은 <소유자>/<이름> 꼴만 남긴다" "$(cc_ci_budget_config repos | tr '\n' ' ')" "o/r p/q.z "

# ---------------------------------------------------------------------------
# 2. Counting: the runner classes, active and all jobs, pages.
# ---------------------------------------------------------------------------
reset
runs_at in_progress 1 "$(run_json 1 aaa pull_request 2026-12-19T00:00:00Z)"
runs_at queued 1 "$(run_json 1 aaa pull_request 2026-12-19T00:00:00Z)"
jobs_at 1 6 "$(job '"ubuntu-latest"' in_progress null),$(job '"macos-14"' queued null),$(job '"self-hosted","macOS"' in_progress null),$(job '' queued null),$(job '"ubuntu-latest"' completed '"success"'),$(job '"ubuntu-latest"' completed '"skipped"')"
check "2 표준과 macOS 를 나눠 세고 self-hosted 와 끝난 잡을 뺀다 — 두 상태에 걸친 실행은 한 번이다" "$(count)" "2/1"
check "2 PR 헤드의 크기는 끝난 잡을 더하고 건너뛴 잡을 뺀다" "$(cat "$ST/o/sizes")" "o/r${TAB}aaa${TAB}3${TAB}1"
n=$(calls)
check "2 새 집계가 있으면 다시 읽지 않는다" "$(count)|$(( $(calls) - n ))" "2/1|0"

rm -f "$ST/o/count"
jobs_at 1 1 "$(job '"ubuntu-latest"' in_progress null)"
check "2 같은 헤드의 크기는 줄지 않는다" "$(count)|$(cut -f3,4 "$ST/o/sizes" | tr '\t' '/')" "1/0|3/1"
rm -f "$ST/o/count"
runs_at in_progress 1 "$(run_json 2 bbb pull_request 2026-12-19T01:00:00Z)"; runs_at queued 0 ""
jobs_at 2 1 "$(job '"ubuntu-latest"' in_progress null)"
count >/dev/null
check "2 새 헤드는 제 크기로 바뀐다" "$(cut -f2,3,4 "$ST/o/sizes" | tr '\t' '/')" "bbb/1/0"

reset
runs_at in_progress 101 "$(run_json 1 aaa push 2026-12-19T00:00:00Z)"
runs_at in_progress 101 "$(run_json 2 bbb push 2026-12-19T00:00:00Z)" "&page=2"
jobs_at 1 101 "$(job '"ubuntu-latest"' in_progress null)"
jobs_at 1 101 "$(job '"macos-15"' in_progress null)" "&page=2"
jobs_at 2 1 "$(job '"ubuntu-latest"' queued null)"
check "2 실행과 잡의 다음 쪽도 읽는다" "$(count)" "2/1"
check "2 push 실행은 레포의 크기가 아니다" "$(cat "$ST/o/sizes")" ""

# ---------------------------------------------------------------------------
# 3. Which repositories are counted when the settings name none.
# ---------------------------------------------------------------------------
reset; : > "$CFG"
iso() { cc_epoch_to_iso "$1"; }
put user '{"login":"O"}'
put 'user/repos?affiliation=owner&sort=pushed&per_page=100&page=1' \
  '[{"full_name":"o/r","archived":false,"pushed_at":"2099-01-01T00:00:00Z"},{"full_name":"o/arch","archived":true,"pushed_at":"2099-01-01T00:00:00Z"},{"full_name":"o/old","archived":false,"pushed_at":"2020-01-01T00:00:00Z"}]'
count >/dev/null
check "3 보관되지 않고 이레 안에 push 된 레포만 센다" "$(cat "$ST/o/repos")" "o/r"
rm -f "$ST/o/count"; : > "$STUB/log"
count >/dev/null
check "3 레포 목록은 한 시간 동안 다시 읽지 않는다" "$(grep -c '^user' "$STUB/log" || true)" "0"
reset; : > "$CFG"; put user '{"login":"someone"}'
count >/dev/null
check "3 로그인한 사용자가 소유자가 아니면 조직의 레포를 읽는다" "$(grep -c '^orgs/o/repos' "$STUB/log" || true)" "1"

# ---------------------------------------------------------------------------
# 4. A count that cannot be read is no count.
# ---------------------------------------------------------------------------
reset
runs_at in_progress 1 "$(run_json 1 aaa push 2026-12-19T00:00:00Z)"
printf '/jobs' > "$STUB/fail"
out=$(count); rc=$?
check "4 한 조회가 실패하면 집계도 실패하고 파일을 남기지 않는다" \
  "$rc|$out|$([ -e "$ST/o/count" ] && echo 있음 || echo 없음)" "1||없음"
reset; printf '20' > "$STUB/slow"
out=$(CC_CI_BUDGET_READ_SECONDS=1; count); rc=$?
check "4 읽기 상한을 넘기면 실패하고 남은 조회를 기다리지 않는다" \
  "$rc|$out|$([ -e "$STUB/answered" ] && echo 기다림 || echo 끊음)" "1||끊음"
reset; seed 3 1
printf '1000\t9\t9\n' > "$ST/o/count"; printf 'runs' > "$STUB/fail"
out=$(count); rc=$?
check "4 묵은 집계는 읽기가 실패해도 쓰지 않는다" "$rc|$out" "1|"

# ---------------------------------------------------------------------------
# 5. The decision: room, the line, the same HEAD again.
# ---------------------------------------------------------------------------
reset; budget 3 2; seed 2 0
check "5 자리가 있으면 통과다" "$(decide R1 A h1 "$NOW")" "통과/2/0/-/0/자리"
check "5 집계에 없는 레포는 표준 잡 하나를 예약해 다음 push 가 보류된다" "$(decide R1 B h2 "$NOW")" "보류/2/0/1/0/-"
check "5 다른 런의 push 는 그 뒤에 선다" "$(decide R2 A h3 "$((NOW + 1))")" "보류/2/0/2/1/-"
check "5 되풀이한 push 와 새 커밋은 자리와 시작을 지킨다" \
  "$(decide R1 B h2 "$((NOW + 5))") $(decide R1 B h9 "$((NOW + 6))")" "보류/2/0/1/0/- 보류/2/0/1/0/-"
seed 3 0
check "5 통과한 HEAD 는 다시 내도 통과이고 새 HEAD 는 다시 판정한다" \
  "$(verdict R1 A h1 "$((NOW + 10))") $(verdict R1 A h1b "$((NOW + 10))")" "통과/자리 보류/-"
reset; budget 3 2; seed 0 2
check "5 macOS 만 차도 보류다" "$(verdict R1 A h1 "$NOW")" "보류/-"
reset; budget 3 2; seed 3 0
decide R1 B h2 "$NOW" >/dev/null
check "5 원장의 열린 보류는 제 시작으로 줄에 돌아온다" "$(decide R1 A h1 "$((NOW + 1))" "$((NOW - 100))")" "보류/3/0/1/-100/-"

# ---------------------------------------------------------------------------
# 6. Reservations end when a count sees the jobs, or after five minutes.
# ---------------------------------------------------------------------------
reset; budget 3 2; seed 2 0
decide R1 A h1 "$NOW" >/dev/null; seed 2 0 h1
check "6 집계가 그 HEAD 를 보면 예약이 풀린다" "$(verdict R1 B h2 "$((NOW + 5))")" "통과/자리"
reset; budget 3 2; seed 2 0
decide R1 A h1 "$NOW" >/dev/null
check "6 예약은 300초 앞에서 서 있고 300초에 풀린다" \
  "$(verdict R1 B h2 "$((NOW + 299))" - 1) $(verdict R1 B h2 "$((NOW + 300))" - 1)" "보류/- 통과/자리"
reset; budget 5 2; seed 1 0; printf 'o/r\tzzz\t4\t0\n' > "$ST/o/sizes"
decide R1 A h1 "$NOW" >/dev/null
check "6 예약은 그 레포의 마지막 PR 헤드 크기다" "$(verdict R1 B h2 "$NOW")" "보류/-"

# ---------------------------------------------------------------------------
# 7. The hour's cap, the ten-minute turn, ended runs.
# ---------------------------------------------------------------------------
reset; budget 3 2; seed 3 0
decide R1 A h1 "$NOW" >/dev/null
check "7 보류는 3599초에 서 있고 3600초에 상한으로 나간다" \
  "$(verdict R1 A h1 "$((NOW + 3599))") $(verdict R1 A h1 "$((NOW + 3600))")" "보류/- 통과/상한"

reset; budget 3 2; seed 3 0
decide R1 A h1 "$NOW" >/dev/null; decide R1 B h2 "$((NOW + 1))" >/dev/null
check "7 기다리는 push 는 런의 구성원이고 다른 런의 구성원이 아니다" "$(members R1 "$NOW")|$(members R2 "$NOW")" "A:기다림:0 B:기다림:0 |"
seed 2 0; cc_ci_budget_poll R1 "$((NOW + 2))"
check "7 자리 하나가 나면 앞선 push 하나만 차례를 받는다" "$(members R1 "$((NOW + 2))")" "A:차례:1 B:기다림:0 "
check "7 쓰지 않은 차례는 600초에 구성원에서 빠진다" \
  "$(members R1 "$((NOW + 601))")|$(members R1 "$((NOW + 602))")" "A:차례:1 B:기다림:0 |B:기다림:0 "
cc_ci_budget_poll R1 "$((NOW + 602))"
check "7 만료된 차례는 다음 push 로 간다" "$(members R1 "$((NOW + 602))")" "B:차례:1 "
check "7 만료된 push 는 다시 낼 때 제 시작으로 줄에 선다" "$(decide R1 A h1 "$((NOW + 603))")" "보류/2/0/1/0/-"
check "7 차례를 받은 push 는 자리가 없어져도 나간다" "$(seed 3 0; verdict R1 B h2 "$((NOW + 604))")" "통과/자리"

reset; budget 3 2; seed 3 0
decide R1 A h1 "$NOW" >/dev/null; decide R1 B h2 "$((NOW + 1))" >/dev/null
seed 2 0; cc_ci_budget_poll R1 "$((NOW + 5))"
since() { cc_ci_budget_run_members "$1" "$2" | awk -F'\t' -v n="$NOW" '{ printf "%s:%s ", $1, ($5 == "-") ? "-" : $5 - n }'; }
check "7 구성원은 나갈 수 있게 된 시각을 싣는다 — 차례는 받은 때, 상한을 넘긴 push 는 상한에 닿은 때" \
  "$(since R1 "$((NOW + 5))")|$(since R1 "$((NOW + 3700))")" "A:5 B:- |B:3601 "
seed 3 0
check "7 차례가 만료된 채 한 시간이 지난 push 는 다시 내면 상한으로 나간다" \
  "$(verdict R1 A h1 "$((NOW + 3700))")" "통과/상한"
cc_ci_budget_drop R1 A; cc_ci_budget_drop R1 B
check "7 줄에서 빼기는 기다리는 push 만 지우고 나간 push 의 예약은 둔다" \
  "$(members R1 "$((NOW + 3700))")|$(entries)|$(cut -f1,10 "$ST/o/queue"/* | tr '\t' '/')" "|1|통과/A"

reset; budget 3 2; seed 3 0
decide R2 A h1 "$NOW" >/dev/null; decide R1 A h2 "$((NOW + 1))" >/dev/null
: > "$RUNS/R2/done"
check "7 끝난 런의 push 는 줄에서 빠진다" "$(decide R1 A h2 "$((NOW + 2))" | cut -d/ -f1,4)|$(entries)" "보류/1|1"

# ---------------------------------------------------------------------------
# 8. An unreadable count holds nothing.
# ---------------------------------------------------------------------------
reset; printf 'runs' > "$STUB/fail"
check "8 집계를 읽지 못하면 미상이고 보류하지 않는다" "$(decide R1 A h1 "$NOW")" "미상/-/-/-/-/판독 실패"
reset; budget 3 2; seed 3 0
decide R1 A h1 "$NOW" >/dev/null; decide R2 A h2 "$NOW" >/dev/null
rm -f "$ST/o/count"; printf 'runs' > "$STUB/fail"
cc_ci_budget_poll R1 "$((NOW + 5))"
check "8 판독이 실패한 폴링은 제 런의 push 에만 차례를 준다" "$(members R1 "$((NOW + 5))")|$(members R2 "$((NOW + 5))")" "A:차례:1 |A:기다림:0 "
check "8 보류하던 push 의 미상은 보류 시작을 싣는다" "$(decide R1 A h1 "$((NOW + 6))")" "미상/-/-/-/0/판독 실패"
reset; budget 3 2; seed 3 0
mkdir -p "$ST/o/queue.lock"
check "8 줄을 잠그지 못하면 미상이다" "$(CC_CI_BUDGET_LOCK_TRIES=1; verdict R1 A h1 "$NOW")" "미상/판독 실패"

# ---------------------------------------------------------------------------
# 9. Foretelling leaves nothing behind.
# ---------------------------------------------------------------------------
reset; budget 3 2; seed 3 0
check "9 예보는 보류를 말하고 줄에 서지 않는다" "$(decide R1 A h1 "$NOW" - 1)|$(entries)" "보류/3/0/1/0/-|0"
decide R1 A h1 "$NOW" >/dev/null; before=$(cat "$ST/o/queue"/*)
seed 0 0
check "9 예보의 통과는 줄의 항목을 바꾸지 않는다" \
  "$(verdict R1 A h1 "$((NOW + 5))" - 1)|$([ "$(cat "$ST/o/queue"/*)" = "$before" ] && echo 그대로)" "통과/자리|그대로"

# ---------------------------------------------------------------------------
# 10. The seconds a push was held, as the CI wait clock reads them.
# ---------------------------------------------------------------------------
L="$WORK/ledger.md"
hold_row() {  # hold_row <상태> <세그먼트> <보류 시작 epoch> <관측 epoch>
  printf -- '- `push 보류` | 교대=1 | 상태=%s | 세그먼트=%s | HEAD=x | 보류 시작=%s | 관측=%s | 사유=- | prev=x\n' \
    "$1" "$2" "$(iso "$3")" "$(iso "$4")" >> "$L"
}
held() { cc_ci_push_hold_seconds "$L" A "$1" "$2"; }
: > "$L"
check "10 보류 행이 없으면 0초다" "$(held "$((NOW - 9000))" "$NOW")" "0"
hold_row 시작 A "$((NOW - 8000))" "$((NOW - 8000))"; hold_row 해제 A "$((NOW - 8000))" "$((NOW - 7000))"
hold_row 시작 B "$((NOW - 6000))" "$((NOW - 6000))"
check "10 닫힌 보류는 제 길이만큼이고 다른 세그먼트의 보류는 세지 않는다" "$(held "$((NOW - 9000))" "$NOW")" "1000"
check "10 시계 앞의 보류 시간은 세지 않는다" "$(held "$((NOW - 7400))" "$NOW")" "400"
hold_row 시작 A "$((NOW - 600))" "$((NOW - 600))"
check "10 열린 보류는 지금까지 센다" "$(held "$((NOW - 9000))" "$NOW")" "1600"
check "10 닫는 행이 없는 보류도 한 시간을 넘지 않는다" "$(held "$((NOW - 9000))" "$((NOW + 90000))")" "4600"

printf '\ntest-ci-budget: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = "0" ]
