#!/usr/bin/env bash
# Test the successor helper (orchestrator/successor.sh): the one writer of the
# follow-up judgment record of a run that ended.
#
# The helper runs from a COPY beside the real `liveness.sh` and a stub
# `rekick.sh`: the stub prints the verdict a case names (`TEST_RK_OUT`) and
# records its arguments, so every mapping from a verdict to a record is held
# here without building a whole previous run. The prohibition lines themselves
# are the re-kickoff suite's. The seams are HOME, XDG_STATE_HOME,
# FLEET_PACE_ROOT, the attention spool root, the boot time
# (`CC_SYSCTL_TEST_VALUES`) and the clock (`SUCCESSOR_NOW_EPOCH`).
#
# What is asserted, and why each is its own check:
#   applied-at           — made once, by the first command but `report` and
#                          `followup`, which write nothing
#   transition table     — every row of the table, for every actor
#   seat liveness        — the shell reading agrees with `SeatTable` of
#                          dashboard_read.py on one spool fixture
#   judge mapping        — 금지 · 대기 · 미룸 · 허용 · unreadable, the unsettled
#                          end and its two-hour cap, the kept and given-back claim
#   claims               — exit 3 for a lost race, exit 4 and `error` for a link
#                          that fails with no file there
#   commit               — `commit.1` only for the seat and the host, the next
#                          number for a person when no follow-up ever started
#   take-over            — from a source without `done`; a follow-up a newer
#                          marker replaced is not started; a person's
#                          `--take-over` passes a claim that reads as alive, but
#                          never a host's, and the replaced holder writes nothing
#   unknown schema       — nothing is written over it
#   session             — the failure count up to `판정 누락`, a child that
#                          gave the claim back, CI without a CLI, one launch
#                          line per started child
#   started              — once: a second call, a follow-up id other than the
#                          record's and the loser of two concurrent calls get 3
#   scan                 — a run whose seat is alive and judged nothing is
#                          `판정 누락 · 좌석 생존`; a seat's own `완료` judgment,
#                          taken without --base, is not overwritten; a run whose
#                          version does not know the record is left alone while it
#                          may have a seat; the two caps and the order; one at a
#                          time on the host and not again within the dispatch
#                          interval; a settled run is not read until one of its
#                          files changes
#   pending              — order, the 14-day window, the cut at five, and the
#                          run to re-kick on the line of a source whose
#                          follow-up started
#   followup             — nothing, one step and two, a marker whose follow-up
#                          never started, a loop, a follow-up under another base
#
# Usage: bash scripts/test-successor.sh

set -uo pipefail

for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
unset CLAUDE_CODE_SESSION_ID CI CC_CLAUDE_BIN
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"

# Without a directory the suite stops here: `cd ""` stays where it is, and the
# trap below would then remove the directory the suite was started from.
WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-successor-test.XXXXXX") || exit 1
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
# shellcheck source=wait-fixture.sh
. "$script_dir/wait-fixture.sh"

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
TAB=$(printf '\t')

FX="$WORK/orch"; mkdir -p "$FX" "$WORK/bin"
cp "$ORCH/successor.sh" "$ORCH/liveness.sh" "$FX/"
SC="$FX/successor.sh"
cat > "$FX/rekick.sh" <<'EOF'
#!/usr/bin/env bash
printf 'rekick %s sid=%s\n' "$*" "${CLAUDE_CODE_SESSION_ID:-}" >> "$TEST_LOG"
[ -z "${TEST_RK_OUT:-}" ] || cat "$TEST_RK_OUT"
[ -z "${TEST_RK_HOLD:-}" ] || { . "$TEST_WAIT_FIXTURE"; wait_until test -e "$TEST_RK_HOLD"; }
exit "${TEST_RK_RC:-0}"
EOF
chmod +x "$FX/rekick.sh"

export HOME="$WORK/home" XDG_STATE_HOME="$WORK/state" FLEET_PACE_ROOT="$WORK/pace"
export CC_CMDS_ATTENTION_ROOT="$WORK/att" TEST_LOG="$WORK/rk.log" TEST_WAIT_FIXTURE="$script_dir/wait-fixture.sh"
mkdir -p "$HOME" "$XDG_STATE_HOME/cc-cmds/run" "$FLEET_PACE_ROOT" "$CC_CMDS_ATTENTION_ROOT/status"
BOOT=1000000000
export CC_SYSCTL_TEST_VALUES="kern.boottime=$BOOT"
NOW=2000000000
export SUCCESSOR_NOW_EPOCH=$NOW
SROOT="$FLEET_PACE_ROOT/successor"
RUNS="$XDG_STATE_HOME/cc-cmds/run"
BASE="$WORK/base"; mkdir -p "$BASE/docs/pipeline-run"
: > "$TEST_LOG"

iso() { jq -rn --argjson e "$1" '$e | todate'; }
# mkrun <id> <done epoch or -> [no-consent] — a source run the gate ended.
mkrun() {
  local id="$1" de="$2" rd="$RUNS/$1"
  mkdir -p "$rd"
  printf '%s\n' "$BASE/docs/pipeline-run/$id.md" > "$rd/ledger-path"
  printf '%s\n' "$WORK/cfg-a" > "$rd/config-dir"
  printf '# 원장\n' > "$BASE/docs/pipeline-run/$id.md"
  if [ "${3:-}" = "no-consent" ]; then
    printf '# 매니페스트\n' > "$BASE/docs/pipeline-run/$id.plan.md"
  else
    printf '# 매니페스트\n- `재킥오프` | 연쇄 상한=3\n' > "$BASE/docs/pipeline-run/$id.plan.md"
  fi
  [ "$de" = "-" ] || printf '%s 종료\n' "$(iso "$de")" > "$rd/done"
}
live_session() { printf '{"last_activity_ms": %s}\n' "${2:-$((NOW * 1000))}" > "$CC_CMDS_ATTENTION_ROOT/status/$1.json"; }
rk_out() { printf 'cc-rekick v1\n판정\t%s\n' "$1" > "$WORK/rk.out"; shift; for l in "$@"; do printf '%s\n' "$l" >> "$WORK/rk.out"; done; }
export TEST_RK_OUT="$WORK/rk.out"
sc() { bash "$SC" "$@"; }
field() { jq -r --arg k "$2" '.[$k] // empty | tostring' "$SROOT/$1/record.json" 2>/dev/null; }
maxn() { local n=0 f m; for f in "$SROOT/$1/$2".*; do [ -e "$f" ] || continue; m=${f##*.}; [ "$m" -gt "$n" ] && n=$m; done; printf '%s' "$n"; }

# ---------------------------------------------------------------------------
# applied-at — made once.
# ---------------------------------------------------------------------------
S0=20261201-000000a0; mkrun "$S0" $((NOW - 3600))
out=$(sc report "$BASE/docs/pipeline-run/$S0.md" "$S0" 2>/dev/null)
check "applied-at: report 는 아무 파일도 만들지 않고, 적용 시각이 없으면 적용 전에 끝난 런이다" \
  "$([ -e "$SROOT" ] && echo y || echo n)/$out" "n/후속 판정: 대상 아님 — 적용 전에 끝남"
SUCCESSOR_NOW_EPOCH=nonsense sc pending --base "$BASE" >/dev/null 2>&1
check "applied-at: 시각을 만들지 못하면 빈 파일을 남기지 않는다" "$([ -e "$SROOT/applied-at" ] && echo y || echo n)" "n"
sc pending --base "$BASE" >/dev/null 2>&1
check "applied-at: 첫 명령이 적용 시각을 만든다" "$(cat "$SROOT/applied-at" 2>/dev/null)" "$(iso "$NOW")"
SUCCESSOR_NOW_EPOCH=$((NOW + 500)) sc pending --base "$BASE" >/dev/null 2>&1
check "applied-at: 다음 명령은 적용 시각을 바꾸지 않는다" "$(cat "$SROOT/applied-at")" "$(iso "$NOW")"
# The cases below run with the application time well before their runs ended.
printf '%s\n' "$(iso $((NOW - 100000)))" > "$SROOT/applied-at"

# ---------------------------------------------------------------------------
# The transition table.
# ---------------------------------------------------------------------------
may() { ( SUCCESSOR_SOURCE_ONLY=1; . "$SC"; sc_may "$@" ) >/dev/null 2>&1 && printf 'y' || printf 'n'; }
while IFS='|' read -r a st wk nx seat want; do
  [ -n "$a" ] || continue
  check "전이: $a · ${st:-기록 없음}${wk:+ · $wk} → $nx (좌석 $seat)" "$(may "$a" "$st" "$wk" "$nx" "$seat")" "$want"
done <<'EOF'
호스트|||열었음|없음|y
좌석|||열지 않음|살아 있음|y
사람|||판정 누락|없음|y
호스트|||기동|없음|n
호스트|대기 중|종료 정착|열지 않음|없음|y
호스트|대기 중|종료 정착|열지 않음|살아 있음|n
호스트|대기 중|시작 하한|대기 중|미상|n
호스트|대기 중|세션 판단|열었음|없음|y
호스트|대기 중|종료 정착|판정 누락|살아 있음|y
좌석|대기 중|세션 판단|열었음|살아 있음|y
사람|대기 중|시작 하한|열지 않음|살아 있음|y
좌석|대기 중|사람 답|열었음|살아 있음|y
사람|대기 중|사람 답|대기 중|없음|y
좌석|대기 중|사람 답|판정 누락|살아 있음|n
호스트|대기 중|사람 답|열었음|없음|n
좌석|판정 누락||열었음|살아 있음|y
사람|판정 누락||대기 중|없음|y
호스트|판정 누락||열지 않음|없음|n
사람|열지 않음||열었음|없음|y
사람|열지 않음||대기 중|없음|y
좌석|열지 않음||열었음|살아 있음|n
호스트|열지 않음||대기 중|없음|n
호스트|열었음||기동|없음|y
좌석|열었음||기동|살아 있음|y
사람|열었음||열었음|없음|y
사람|열었음||열지 않음|없음|y
좌석|열었음||열지 않음|살아 있음|n
호스트|열었음||열었음|없음|n
EOF

# ---------------------------------------------------------------------------
# Seat liveness against SeatTable.
# ---------------------------------------------------------------------------
SP="$WORK/spool"; mkdir -p "$SP/status"
printf '{"last_activity_ms": %s}\n' $(( (BOOT + 10) * 1000 )) > "$SP/status/alive.json"
printf '{"last_activity_ms": %s}\n' $(( (BOOT - 10) * 1000 )) > "$SP/status/old.json"
printf '{"last_activity_ms": true}\n' > "$SP/status/flag.json"
printf '{"last_activity_ms": %s}\n' $(( (BOOT + 10) * 1000 )) > "$SP/status/we_ird.json"
printf 'not json' > "$SP/status/junk.json"
for c in alive old flag "we/ird" junk missing ".hidden" "old,alive"; do
  rd="$WORK/seat-$RANDOM"; mkdir -p "$rd"
  printf '%s\n' "$c" | tr ',' '\n' > "$rd/session-lineage"
  sh_v=$(CC_CMDS_ATTENTION_ROOT="$SP" bash -c 'SUCCESSOR_SOURCE_ONLY=1; . "$1"; sc_seat_state "$2"' _ "$SC" "$rd")
  py_v=$(CC_CMDS_ATTENTION_ROOT="$SP" python3 -c '
import sys
sys.path.insert(0, sys.argv[1])
import dashboard_read as d
v = d.SeatTable(boot=int(sys.argv[2])).seat_active(sys.argv[3])
print({None: "미상", True: "살아 있음", False: "없음"}[v])' "$ORCH" "$BOOT" "$rd")
  check "좌석 생존: 계보 '$c' 에서 셸과 SeatTable 이 같다" "$sh_v" "$py_v"
done
rd="$WORK/seat-none"; mkdir -p "$rd"; printf 'alive\n' > "$rd/session-lineage"
check "좌석 생존: 스풀 루트가 없으면 미상" \
  "$(CC_CMDS_ATTENTION_ROOT="$WORK/no-spool" bash -c 'SUCCESSOR_SOURCE_ONLY=1; . "$1"; sc_seat_state "$2"' _ "$SC" "$rd")" "미상"
: > "$rd/host-started"
check "좌석 생존: host-started 가 있으면 살아 있는 계보도 좌석 없음" \
  "$(CC_CMDS_ATTENTION_ROOT="$SP" bash -c 'SUCCESSOR_SOURCE_ONLY=1; . "$1"; sc_seat_state "$2"' _ "$SC" "$rd")" "없음"

# ---------------------------------------------------------------------------
# judge — the verdict mapping.
# ---------------------------------------------------------------------------
S1=20261201-00000001; mkrun "$S1" $((NOW - 3600))
rk_out 금지 "금지선${TAB}L7${TAB}원천 매니페스트에 재킥오프 동의 행이 없습니다" "사실${TAB}종료 토큰${TAB}마감"
out=$(sc judge --source "$S1" --base "$BASE" --actor 호스트 2>/dev/null); rc=$?
check "judge 금지: 종료 0" "$rc" "0"
check "judge 금지: 출력을 그대로 낸다" "$(printf '%s\n' "$out" | sed -n '1p')" "cc-rekick v1"
check "judge 금지: 열지 않음" "$(field "$S1" 상태)" "열지 않음"
check "judge 금지: 사유가 금지선 줄" "$(field "$S1" 사유)" "금지선${TAB}L7${TAB}원천 매니페스트에 재킥오프 동의 행이 없습니다"
check "judge 금지: 선점을 반납한다" "$([ -e "$SROOT/$S1/release.$(maxn "$S1" claim)" ] && echo y)" "y"
check "judge 호스트: --claim 으로 선점 파일을 넘긴다" "$(grep -c -- "--claim $SROOT/$S1/claim.1" "$TEST_LOG")" "1"
check "judge 호스트: 선점의 세션 id 를 CLAUDE_CODE_SESSION_ID 로 둔다" \
  "$(grep -- "--claim" "$TEST_LOG" | tail -1 | sed 's/.*sid=//')" "$(awk -F '\t' '$1 == "세션" { print $2 }' "$SROOT/$S1/claim.1")"
check "judge: 기록 한 건 스키마" "$(field "$S1" schema)" "cc-successor v1"

S2=20261201-00000002; mkrun "$S2" $((NOW - 3600))
rk_out 대기 "대기${TAB}원천승인${TAB}원천승인 a1${TAB}승인할까요?" "대기${TAB}베이스설계${TAB}7.8${TAB}지금 해시로 묶을까요?"
sc judge --source "$S2" --base "$BASE" --actor 호스트 >/dev/null 2>&1
check "judge 대기: 대기 중 · 사람 답" "$(field "$S2" 상태) · $(field "$S2" '대기 종류')" "대기 중 · 사람 답"
check "judge 대기: 질문 두 건과 키" "$(jq -r '[.["질문"][] | .["키"]] | join(",")' "$SROOT/$S2/record.json")" "원천승인 a1,7.8"

S3=20261201-00000003; mkrun "$S3" $((NOW - 3600))
rk_out 미룸 "사실${TAB}재킥 하한${TAB}2033-05-18T05:00:00Z" "사실${TAB}시작 하한${TAB}2033-05-18T04:00:00Z"
sc judge --source "$S3" --base "$BASE" --actor 호스트 >/dev/null 2>&1
check "judge 미룸: 대기 중 · 시작 하한" "$(field "$S3" '대기 종류')" "시작 하한"
check "judge 미룸: 다시 볼 시각이 시작 하한" "$(field "$S3" '다시 볼 시각')" "2033-05-18T04:00:00Z"

S4=20261201-00000004; mkrun "$S4" $((NOW - 3600)); printf 'seat-4\n' > "$RUNS/$S4/session-lineage"; live_session seat-4
rk_out 허용
CLAUDE_CODE_SESSION_ID=seat-4 sc judge --source "$S4" --base "$BASE" --actor 좌석 >/dev/null 2>&1
check "judge 허용(좌석): 대기 중 · 세션 판단" "$(field "$S4" '대기 종류')" "세션 판단"
check "judge 허용(좌석): 선점을 쥔 채 둔다" "$([ -e "$SROOT/$S4/release.1" ] && echo released || echo kept)" "kept"
check "judge 좌석: --claim 을 넘기지 않는다" "$(tail -1 "$TEST_LOG" | grep -c -- '--claim')" "0"
CLAUDE_CODE_SESSION_ID=seat-4 sc judge --source "$S4" --base "$BASE" --actor 좌석 >/dev/null 2>&1
check "judge: 자기 세션의 선점을 다시 쓴다" "$(maxn "$S4" claim)" "1"

S5=20261201-00000005; mkrun "$S5" $((NOW - 3600))
printf 'garbage\n' > "$WORK/rk.out"
sc judge --source "$S5" --base "$BASE" --actor 호스트 >/dev/null 2>&1; rc=$?
check "judge 읽을 수 없는 출력: 종료 1" "$rc" "1"
check "judge 읽을 수 없는 출력: 기록 없음" "$([ -e "$SROOT/$S5/record.json" ] && echo y || echo n)" "n"
check "judge 읽을 수 없는 출력: 반납" "$([ -e "$SROOT/$S5/release.1" ] && echo y)" "y"
rk_out 허용; TEST_RK_RC=1 sc judge --source "$S5" --base "$BASE" --actor 호스트 >/dev/null 2>&1; rc=$?
check "judge 0 아닌 종료: 종료 1, 기록 없음" "$rc/$([ -e "$SROOT/$S5/record.json" ] && echo y || echo n)" "1/n"

S6=20261201-00000006; mkrun "$S6" $((NOW - 3600))
rk_out 금지 "금지선${TAB}L1${TAB}원천 런은 게이트가 끝내지 않았습니다" "금지선${TAB}L7${TAB}동의 없음"
sc judge --source "$S6" --base "$BASE" --actor 호스트 >/dev/null 2>&1
check "judge L1: 다른 금지선이 있어도 대기 중 · 종료 정착" "$(field "$S6" 상태) · $(field "$S6" '대기 종류')" "대기 중 · 종료 정착"
SUCCESSOR_NOW_EPOCH=$((NOW + 7200)) sc judge --source "$S6" --base "$BASE" --actor 호스트 >/dev/null 2>&1
check "judge L1: done 뒤 2시간을 넘으면 열지 않음" "$(field "$S6" 상태)" "열지 않음"
check "judge L1: 사유는 마지막 금지선 줄" "$(field "$S6" 사유 | grep -c '^금지선')" "2"

S7=20261201-00000007; mkrun "$S7" -
sc judge --source "$S7" --base "$BASE" --actor 호스트 >/dev/null 2>&1; rc=$?
check "judge done 없음: 아무것도 기록하지 않는다" "$rc/$([ -d "$SROOT/$S7" ] && echo y || echo n)" "1/n"

S8=20261201-00000008; mkrun "$S8" $((NOW - 3600))
CLAUDE_CODE_SESSION_ID=person-8 sc judge --source "$S8" --base "$BASE" --actor 사람 >/dev/null 2>&1; rc=$?
check "judge 사람: 선점만 하고 rekick 을 부르지 않는다" "$rc/$(maxn "$S8" claim)/$([ -e "$SROOT/$S8/record.json" ] && echo y || echo n)/$(grep -c "$S8" "$TEST_LOG")" "0/1/n/0"

# ---------------------------------------------------------------------------
# Claims — 3 and 4.
# ---------------------------------------------------------------------------
live_session person-8
rk_out 허용
sc judge --source "$S8" --base "$BASE" --actor 호스트 >/dev/null 2>&1; rc=$?
check "선점: 살아 있는 사람의 선점 앞에서 호스트는 종료 3" "$rc" "3"
rm -f "$CC_CMDS_ATTENTION_ROOT/status/person-8.json"
sc judge --source "$S8" --base "$BASE" --actor 호스트 >/dev/null 2>&1; rc=$?
check "선점: 세션이 사라진 선점은 이어받는다" "$rc/$(maxn "$S8" claim)" "0/2"
check "선점: 앞 선점 파일을 지우지 않는다" "$([ -e "$SROOT/$S8/claim.1" ] && echo y)" "y"

S9=20261201-00000009; mkrun "$S9" $((NOW - 3600))
cat > "$WORK/bin/ln" <<'EOF'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in */claim.*) echo "ln: Operation not permitted" >&2; exit 1 ;; esac; done
exec /bin/ln "$@"
EOF
chmod +x "$WORK/bin/ln"
PATH="$WORK/bin:$PATH" sc judge --source "$S9" --base "$BASE" --actor 호스트 >/dev/null 2>&1; rc=$?
check "선점: 링크가 파일 없이 실패하면 종료 4" "$rc" "4"
check "선점: 원인 한 줄이 error 에 남는다" "$(grep -c 'Operation not permitted' "$SROOT/$S9/error" 2>/dev/null)" "1"
rm -f "$WORK/bin/ln"

# ---------------------------------------------------------------------------
# commit, opened, started, release.
# ---------------------------------------------------------------------------
G="$WORK/ground.txt"; printf '세 조건 모두 예\n' > "$G"
CLAUDE_CODE_SESSION_ID=seat-4 sc commit --source "$S4" --successor 20261202-0000000a >/dev/null 2>&1; rc=$?
check "commit 좌석: commit.1 을 만든다" "$rc/$(maxn "$S4" commit)" "0/1"
CLAUDE_CODE_SESSION_ID=seat-4 sc commit --source "$S4" --successor 20261202-0000000b >/dev/null 2>&1; rc=$?
check "commit 좌석: 둘째 표지는 종료 3" "$rc/$(maxn "$S4" commit)" "3/1"
CLAUDE_CODE_SESSION_ID=seat-4 sc opened --source "$S4" --ground "$G" >/dev/null 2>&1
check "opened: 열었음 · 후속 · 기동 대기" "$(field "$S4" 상태)/$(field "$S4" 후속)/$(field "$S4" 기동)" "열었음/20261202-0000000a/대기"
check "opened: 근거가 남는다" "$(field "$S4" 근거)" "세 조건 모두 예"
sc started --source "$S4" --successor 20261202-0000000b >/dev/null 2>&1; rc=$?
check "started: 기록과 다른 후속 id 는 종료 3, 기동 대기 그대로" "$rc/$(field "$S4" 기동)" "3/대기"
sc started --source "$S4" --successor 20261202-0000000a >/dev/null 2>&1; rc=$?
check "started: 기록의 후속 id 면 기동 예" "$rc/$(field "$S4" 기동)" "0/예"
sc started --source "$S4" --successor 20261202-0000000a >/dev/null 2>&1; rc=$?
check "started: 두 번째는 종료 3 이고 기동 예 그대로" "$rc/$(field "$S4" 기동)" "3/예"
sc started --source "$S4" --successor ../x >/dev/null 2>&1; rc=$?
check "started: --successor 가 런 id 가 아니면 종료 2" "$rc" "2"
sc started --source "$S4" >/dev/null 2>&1; rc=$?
check "started: --successor 없이는 종료 2" "$rc" "2"

# Two starters at once: exactly one marks it.
S16=20261201-00000016; mkrun "$S16" $((NOW - 3600)); printf 'seat-16\n' > "$RUNS/$S16/session-lineage"; live_session seat-16
rk_out 허용
CLAUDE_CODE_SESSION_ID=seat-16 sc judge --source "$S16" --base "$BASE" --actor 좌석 >/dev/null 2>&1
CLAUDE_CODE_SESSION_ID=seat-16 sc commit --source "$S16" --successor 20261202-000000e1 >/dev/null 2>&1
CLAUDE_CODE_SESSION_ID=seat-16 sc opened --source "$S16" --ground "$G" >/dev/null 2>&1
( sc started --source "$S16" --successor 20261202-000000e1 >/dev/null 2>&1; echo $? > "$WORK/st16.a" ) &
pa=$!
( sc started --source "$S16" --successor 20261202-000000e1 >/dev/null 2>&1; echo $? > "$WORK/st16.b" ) &
pb=$!
wait "$pa" "$pb"
check "started: 동시에 둘이 부르면 하나만 0, 다른 하나는 3" "$(sort "$WORK/st16.a" "$WORK/st16.b" | tr '\n' ' ')" "0 3 "
check "started: 동시 호출 뒤 기동 예" "$(field "$S16" 기동)" "예"

# A person takes over: the previous follow-up never started, so the next number.
S10=20261201-00000010; mkrun "$S10" $((NOW - 3600))
CLAUDE_CODE_SESSION_ID=person-10 sc judge --source "$S10" --base "$BASE" --actor 사람 >/dev/null 2>&1
CLAUDE_CODE_SESSION_ID=person-10 sc commit --source "$S10" --successor 20261202-000000c1 --actor 사람 >/dev/null 2>&1
CLAUDE_CODE_SESSION_ID=person-10 sc commit --source "$S10" --successor 20261202-000000c2 --actor 사람 >/dev/null 2>&1; rc=$?
check "commit 사람: 앞 후속 매니페스트가 없으면 다음 번호" "$rc/$(maxn "$S10" commit)" "0/2"
# launched <follow-up id> — its ledger holds the row of one launched shift.
launched() { printf -- '- `교대 기동` | 서수=1\n' >> "$BASE/docs/pipeline-run/$1.md"; }
launched 20261202-000000c2
CLAUDE_CODE_SESSION_ID=person-10 sc commit --source "$S10" --successor 20261202-000000c3 --actor 사람 >/dev/null 2>&1; rc=$?
check "commit 사람: 앞 후속이 기동됐으면 종료 3" "$rc/$(maxn "$S10" commit)" "3/2"
CLAUDE_CODE_SESSION_ID=person-10 sc release --source "$S10" >/dev/null 2>&1
check "release: 자기 표지가 있고 열었음이 아니면 열지 않음 · 동결 중단" "$(field "$S10" 상태)/$(field "$S10" 사유)/$(field "$S10" 후속)" "열지 않음/동결 중단/20261202-000000c2"
check "release: 선점을 반납한다" "$([ -e "$SROOT/$S10/release.$(maxn "$S10" claim)" ] && echo y)" "y"

# A source that ended without `done`: the claim is all a person's judge takes, so
# the take-over goes through to the end, and a stop gives the claim back.
pn() { local s="$1"; shift; CLAUDE_CODE_SESSION_ID="$s" sc "$@" >/dev/null 2>&1; }
man_of() { printf '# m\n' > "$BASE/docs/pipeline-run/$1.plan.md"; }
S20=20261201-00000020; mkrun "$S20" -
pn person-20 judge --source "$S20" --base "$BASE" --actor 사람; rc=$?
check "judge 사람: done 없는 원천도 선점하고 기록하지 않는다" "$rc/$(maxn "$S20" claim)/$([ -e "$SROOT/$S20/record.json" ] && echo y || echo n)" "0/1/n"
pn person-20 commit --source "$S20" --successor 20261202-000000f1; a=$?
man_of 20261202-000000f1
pn person-20 opened --source "$S20" --ground "$G"; b=$?
pn person-20 started --source "$S20" --successor 20261202-000000f1; c=$?
check "done 없는 원천: commit · opened · started 가 이어진다" "$a$b$c/$(field "$S20" 담당)/$(field "$S20" 후속)/$(field "$S20" 기동)" "000/사람/20261202-000000f1/예"
S21=20261201-00000021; mkrun "$S21" -; rm -rf "${RUNS:?}/$S21"
pn person-21 judge --source "$S21" --base "$BASE" --actor 사람; a=$?
pn person-21 release --source "$S21" --base "$BASE"; b=$?
check "done 없는 원천: commit 전 release 는 반납만 한다" "$a$b/$([ -e "$SROOT/$S21/release.1" ] && echo y)/$([ -e "$SROOT/$S21/record.json" ] && echo y || echo n)" "00/y/n"
pn person-21 judge --source "$S21" --base "$BASE" --actor 사람
pn person-21 commit --source "$S21" --successor 20261202-000000f2 --base "$BASE"; rc=$?
check "런 디렉터리가 없는 원천: --base 를 넘긴 commit 은 표지를 만든다" "$rc/$(maxn "$S21" commit)" "0/1"

# A take-over of a follow-up that waits to start (F1), stopped after its own
# marker (F2). opened_f1 <source> <F1> — a seat opened F1, its claim given back.
opened_f1() {
  mkrun "$1" $((NOW - 3600)); rk_out 허용
  pn "seat-$1" judge --source "$1" --base "$BASE" --actor 좌석
  pn "seat-$1" commit --source "$1" --successor "$2"; man_of "$2"
  pn "seat-$1" opened --source "$1" --ground "$G"
}
S22=20261201-00000022; opened_f1 "$S22" 20261202-0000a221
pn person-22 judge --source "$S22" --base "$BASE" --actor 사람
pn person-22 commit --source "$S22" --successor 20261202-0000a222; rc=$?
check "대체: 기동 대기인 앞 후속이면 사람의 다음 표지를 만든다" "$rc/$(maxn "$S22" commit)/$(field "$S22" 후속)" "0/2/20261202-0000a221"
sc started --source "$S22" --successor 20261202-0000a221 >/dev/null 2>&1; rc=$?
check "대체: 사람의 세션이 release 없이 사라져도 앞 후속의 started 는 3 이다" "$rc/$(field "$S22" 기동)" "3/대기"
check "대체: 보고는 대체된 후속이 기동되지 않음을 덧붙인다" "$(sc report "$BASE/docs/pipeline-run/$S22.md" "$S22" 2>/dev/null)" \
  "후속 판정: 열었음 — 후속 20261202-0000a221 · 담당 좌석 · 기동 대기($(iso "$NOW")부터) (더 새 개설 표지로 대체됨 — 기동하지 않음)"
pn person-22b judge --source "$S22" --base "$BASE" --actor 사람
pn person-22b commit --source "$S22" --successor 20261202-0000a223; man_of 20261202-0000a223
pn person-22b opened --source "$S22" --ground "$G"; a=$?
sc started --source "$S22" --successor 20261202-0000a223 >/dev/null 2>&1; b=$?
check "대체: 다시 이어받은 후속은 열리고 기동된다" "$a$b/$(field "$S22" 후속)/$(field "$S22" 기동)" "00/20261202-0000a223/예"

S23=20261201-00000023; opened_f1 "$S23" 20261202-0000a231
pn person-23 judge --source "$S23" --base "$BASE" --actor 사람
pn person-23 commit --source "$S23" --successor 20261202-0000a232
pn person-23 release --source "$S23"
check "release: 앞 후속의 열었음 위에도 열지 않음 · 동결 중단을 쓴다" "$(field "$S23" 상태)/$(field "$S23" 사유)/$(field "$S23" 후속)" "열지 않음/동결 중단/20261202-0000a232"

# F1 started and a newer marker whose follow-up has no manifest beside it.
S24=20261201-00000024; opened_f1 "$S24" 20261202-0000a241
sc started --source "$S24" --successor 20261202-0000a241 >/dev/null 2>&1; launched 20261202-0000a241
printf '후속\t20261202-0000a242\n행위자\t사람\n세션\tperson-old\n' > "$SROOT/$S24/commit.2"
pn person-24 judge --source "$S24" --base "$BASE" --actor 사람
pn person-24 commit --source "$S24" --successor 20261202-0000a243; rc=$?
check "commit 사람: 가장 새 표지가 아니어도 기동된 후속이 있으면 종료 3" "$rc/$(maxn "$S24" commit)/$(field "$S24" 후속)" "3/2/20261202-0000a241"

# F1 recorded as started whose ledger shows no launched shift: a ledger that
# cannot be read counts as started, and one without the row does not.
S27=20261201-00000027; opened_f1 "$S27" 20261202-0000a271
sc started --source "$S27" --successor 20261202-0000a271 >/dev/null 2>&1
mkdir -p "$RUNS/20261202-0000a271"; : > "$RUNS/20261202-0000a271/ledger-path"
printf '2033-05-18T02:00:00Z\t20261202-0000a270\n2033-05-18T03:00:00Z\t20261202-0000a271\n' > "$SROOT/$S27/start.launches"
check "보고: 교대 기동 행이 없는 기동 예는 그 후속의 시도 횟수를 붙인다" "$(sc report "$BASE/docs/pipeline-run/$S27.md" "$S27" 2>/dev/null)" \
  "후속 판정: 열었음 — 후속 20261202-0000a271 · 담당 좌석 · 기동 예(교대 기동 없음 · 시도 1회)"
pn person-27 judge --source "$S27" --base "$BASE" --actor 사람
pn person-27 decline --source "$S27" --ground "$G" --actor 사람; rc=$?
check "decline 사람: 새 개설 표지 없이는 열었음을 바꾸지 않는다" "$rc/$(field "$S27" 상태)" "1/열었음"
mkdir "$BASE/docs/pipeline-run/20261202-0000a271.md"
pn person-27 judge --source "$S27" --base "$BASE" --actor 사람
pn person-27 commit --source "$S27" --successor 20261202-0000a272; rc=$?
check "commit 사람: 앞 후속의 원장을 읽을 수 없으면 종료 3" "$rc" "3"
rmdir "$BASE/docs/pipeline-run/20261202-0000a271.md"
pn person-27 commit --source "$S27" --successor 20261202-0000a272; a=$?
pn person-27 opened --source "$S27" --ground "$G"; b=$?
check "commit 사람: 기동 예라도 교대 기동 행이 없으면 다음 후속을 연다" "$a$b/$(field "$S27" 후속)/$(field "$S27" 기동)" "00/20261202-0000a272/대기"
launched 20261202-0000a272
pn person-27 judge --source "$S27" --base "$BASE" --actor 사람
pn person-27 decline --source "$S27" --ground "$G" --actor 사람; rc=$?
check "decline 사람: 기동된 후속의 열었음은 바꾸지 않는다" "$rc/$(field "$S27" 상태)" "1/열었음"

# A started follow-up whose worktree was deleted: its ledger is the one its run
# directory names, else the one under the base.
for led in "$WORK/elsewhere.md" "$BASE/docs/pipeline-run/20261202-0000a361.md"; do
  S38=20261201-00000038; [ "$led" = "$WORK/elsewhere.md" ] || S38=20261201-00000039
  opened_f1 "$S38" 20261202-0000a361
  sc started --source "$S38" --successor 20261202-0000a361 >/dev/null 2>&1
  printf '<!-- cc-run-manifest v1; run-id=x; origin-worktree=%s; -->\n' "$WORK/gone-wt" > "$BASE/docs/pipeline-run/20261202-0000a361.plan.md"
  rm -rf "${RUNS:?}/20261202-0000a361"
  if [ "$led" = "$WORK/elsewhere.md" ]; then
    mkdir -p "$RUNS/20261202-0000a361"; printf '%s\n' "$led" > "$RUNS/20261202-0000a361/ledger-path"
  fi
  printf -- '- `교대 기동` | 서수=1\n' > "$led"
  pn "person-$S38" judge --source "$S38" --base "$BASE" --actor 사람
  pn "person-$S38" commit --source "$S38" --successor 20261202-0000a362; rc=$?
  check "commit 사람: 워크트리가 지워진 후속도 ${led#"$WORK/"} 의 교대 기동 행으로 기동된 것으로 읽는다" "$rc/$(maxn "$S38" commit)" "3/1"
done

# --take-over: the holder still reads as alive.
claim_of() { awk -F '\t' -v k="$2" '$1 == k { print $2 }' "$SROOT/$1/claim.$(maxn "$1" claim)"; }
for who in 좌석 사람; do
  S28=20261201-00000028; [ "$who" = 좌석 ] || S28=20261201-00000029
  mkrun "$S28" $((NOW - 3600)); printf 'hold-%s\n' "$S28" > "$RUNS/$S28/session-lineage"; live_session "hold-$S28"
  rk_out 허용
  pn "hold-$S28" judge --source "$S28" --base "$BASE" --actor "$who"
  err=$(CLAUDE_CODE_SESSION_ID="person-$S28" sc judge --source "$S28" --base "$BASE" --actor 사람 2>&1 >/dev/null); rc=$?
  check "넘겨받기: $who 의 선점이 살아 있으면 그냥 부른 사람은 3 이고 보유자를 본다" \
    "$rc/$(printf '%s\n' "$err" | grep -cF "행위자 $who · 세션 hold-$S28 · 시각 $(iso "$NOW")")" "3/1"
  pn "person-$S28" judge --source "$S28" --base "$BASE" --actor 사람 --take-over; rc=$?
  check "넘겨받기: --take-over 는 $who 의 다음 번호를 쥔다" "$rc/$(maxn "$S28" claim)/$(claim_of "$S28" 행위자)/$(claim_of "$S28" 세션)" "0/2/사람/person-$S28"
  live_session "person-$S28"
  pn "hold-$S28" commit --source "$S28" --successor 20261202-0000a281; a=$?
  pn "hold-$S28" opened --source "$S28" --ground "$G"; b=$?
  pn "hold-$S28" decline --source "$S28" --ground "$G"; c=$?
  check "넘겨받기: 넘겨받힌 $who 의 쓰기는 모두 거절된다" "$a$b$c/$(maxn "$S28" commit)" "333/0"
done
pn "person-$S28" commit --source "$S28" --successor 20261202-0000a282; a=$?
pn "person-$S28" opened --source "$S28" --ground "$G"; b=$?
pn "hold-$S28" started --source "$S28" --successor 20261202-0000a281; c=$?
check "넘겨받기: 넘겨받은 사람이 연 뒤 앞 세션의 started 는 제 후속을 표시하지 못한다" "$a$b$c/$(field "$S28" 후속)/$(field "$S28" 기동)" "003/20261202-0000a282/대기"

S30=20261201-00000030; mkrun "$S30" $((NOW - 3600)); : > "$RUNS/$S30/host-started"
sc judge --source "$S30" --base "$BASE" --actor 호스트 >/dev/null 2>&1
mkdir -p "$SROOT/$S30"
printf '행위자\t호스트\n세션\thost-30\npid\t%s\n지문\t\n시각\t%s\n' "$$" "$(iso "$NOW")" > "$SROOT/$S30/claim.$(( $(maxn "$S30" claim) + 1 ))"
before=$(maxn "$S30" claim)
pn person-30 judge --source "$S30" --base "$BASE" --actor 사람 --take-over; rc=$?
check "넘겨받기: 살아 있는 호스트의 선점은 지문이 비어도 넘겨받지 않는다" "$rc/$(maxn "$S30" claim)" "3/$before"
sc judge --source "$S30" --base "$BASE" --actor 호스트 --take-over >/dev/null 2>&1; a=$?
sc release --source "$S30" --take-over >/dev/null 2>&1; b=$?
check "넘겨받기: 사람의 judge 가 아니면 --take-over 는 종료 2" "$a$b" "22"

# The same session: its seat claim is kept without the flag and becomes a
# person's with it.
S31=20261201-00000031; mkrun "$S31" $((NOW - 3600)); printf 'both-31\n' > "$RUNS/$S31/session-lineage"; live_session both-31
rk_out 허용
pn both-31 judge --source "$S31" --base "$BASE" --actor 좌석
pn both-31 judge --source "$S31" --base "$BASE" --actor 사람; a=$(claim_of "$S31" 행위자)
pn both-31 judge --source "$S31" --base "$BASE" --actor 사람 --take-over
check "넘겨받기: 자기 좌석 선점은 --take-over 때만 사람의 것이 된다" "$a/$(claim_of "$S31" 행위자)/$(maxn "$S31" claim)" "좌석/사람/2"

# A person's answers, given by a relative path, are kept for the next judge.
printf '원천승인 a1\t예\n' > "$WORK/answers"
S32=20261201-00000032; mkrun "$S32" $((NOW - 3600)); rk_out 금지 "금지선${TAB}L7${TAB}x"
( cd "$WORK" && pn person-32 judge --source "$S32" --base "$BASE" --actor 사람 --asked answers )
check "judge 사람: --asked 사본을 남긴다" "$(cat "$SROOT/$S32/asked" 2>/dev/null)" "$(cat "$WORK/answers")"
pn person-32 release --source "$S32"
S33=20261201-00000033; mkrun "$S33" $((NOW - 3600))
( cd "$WORK" && CLAUDE_CODE_SESSION_ID='' sc judge --source "$S33" --base "$BASE" --actor 호스트 --asked answers >/dev/null 2>&1 )
check "judge: 상대 경로의 --asked 는 남긴 사본의 경로로 넘긴다" "$(grep -c -- "$S33.*--asked $SROOT/$S33/asked" "$TEST_LOG")" "1"

# A record of a schema this program does not know.
S34=20261201-00000034; mkrun "$S34" $((NOW - 3600)); mkdir -p "$SROOT/$S34"
printf '{"schema":"cc-successor v9","상태":"대기 중","대기 종류":"세션 판단","후속":"x"}\n' > "$SROOT/$S34/record.json"
before=$(cat "$SROOT/$S34/record.json"); rk_out 허용
sc judge --source "$S34" --base "$BASE" --actor 호스트 >/dev/null 2>&1; a=$?
pn seat-34 decline --source "$S34" --ground "$G"; b=$?
check "schema: 모르는 기록에는 선점도 쓰기도 하지 않고 종료 1" "$a$b/$(maxn "$S34" claim)/$([ "$(cat "$SROOT/$S34/record.json")" = "$before" ] && echo same)" "11/0/same"

# The seat's three waits.
S35=20261201-00000035; mkrun "$S35" $((NOW - 3600)); printf 'seat-35\n' > "$RUNS/$S35/session-lineage"; live_session seat-35
rk_out 미룸 "사실${TAB}시작 하한${TAB}2033-05-18T04:00:00Z"
pn seat-35 judge --source "$S35" --base "$BASE" --actor 좌석
SUCCESSOR_NOW_EPOCH=$((NOW + 60)) pn seat-35 hold --source "$S35" --base "$BASE"; rc=$?
check "hold: 시작 하한 대기의 갱신 시각만 새로 쓰고 rekick hold 를 부른다" \
  "$rc/$(field "$S35" '대기 종류')/$(field "$S35" '갱신 시각')/$(grep -c "^rekick hold --prev $S35 " "$TEST_LOG")" "0/시작 하한/$(iso $((NOW + 60)))/1"
pn seat-35 await --source "$S35" --base "$BASE" --timeout 5; rc=$?
check "await: 대기 중 · 종료 정착을 쓰고 rekick await 를 부른다" \
  "$rc/$(field "$S35" '대기 종류')/$(grep -c "^rekick await --arg $S35 --timeout 5 " "$TEST_LOG")" "0/종료 정착/1"
printf '대기\t채점\t조건 2\t이어서 할까요?\n' > "$WORK/q"
pn seat-35 ask --source "$S35" --question "$WORK/q"; rc=$?
check "ask: 대기 중 · 사람 답과 질문을 쓰고 선점을 반납한다" \
  "$rc/$(field "$S35" '대기 종류')/$(jq -r '.["질문"][0]["질문"]' "$SROOT/$S35/record.json")/$([ -e "$SROOT/$S35/release.$(maxn "$S35" claim)" ] && echo y)" "0/사람 답/이어서 할까요?/y"

# The session that opened a follow-up and takes it over again, then stops.
S25=20261201-00000025; mkrun "$S25" $((NOW - 3600))
pn person-25 judge --source "$S25" --base "$BASE" --actor 사람
pn person-25 commit --source "$S25" --successor 20261202-0000a251; man_of 20261202-0000a251
pn person-25 opened --source "$S25" --ground "$G"
pn person-25 judge --source "$S25" --base "$BASE" --actor 사람
pn person-25 release --source "$S25"
check "release: 이미 연 자기 후속의 기록은 그대로 둔다" "$(field "$S25" 상태)/$(field "$S25" 후속)/$(field "$S25" 기동)" "열었음/20261202-0000a251/대기"

# A person's re-kickoff stopped while closing the source, the manifest of the
# new run already written: with `opened` not called yet, no record is left that
# the host tick would start.
S26=20261201-00000026; mkrun "$S26" -
pn person-26 judge --source "$S26" --base "$BASE" --actor 사람
pn person-26 commit --source "$S26" --successor 20261202-0000a261 --base "$BASE"; man_of 20261202-0000a261
pn person-26 release --source "$S26" --base "$BASE"
sc started --source "$S26" --successor 20261202-0000a261 --base "$BASE" >/dev/null 2>&1; rc=$?
check "원천을 닫다 멈춤: 열지 않음 · 동결 중단이고 그 후속은 기동으로 표시되지 않는다" "$rc/$(field "$S26" 상태)/$(field "$S26" 사유)/$(field "$S26" 후속)/$(field "$S26" 기동)" "1/열지 않음/동결 중단/20261202-0000a261/"
# The order itself is skill text, so the text is what is held: the one bullet
# that calls `opened` puts it after 7.8 on a person's path, and 7.8 says what
# its exit 1 does.
RKMD="$repo_root/plugins/cc-cmds/skills/autopilot/references/rekickoff.md"
check "스킬 문면: 사람의 경로에서 opened 는 원천을 닫는 7.8 뒤에 부른다" \
  "$(grep -F 'successor.sh opened --source' "$RKMD" | grep -cF "**After the last write of item 7** — after 7.8 on a person's re-kickoff")/$(grep -cF 'successor.sh opened --source' "$RKMD")" "1/1"
check "스킬 문면: 7.8 은 종료 1 에서 멈춘다고 적는다" \
  "$(grep -F 'Close the source run: `gate.sh end-abandoned' "$RKMD" | grep -F 'Exit 1 means the source was not closed in full.' | grep -cF 'Stop like any failure above in either case')" "1"

# ---------------------------------------------------------------------------
# session — failure count, a child that concluded, CI.
# ---------------------------------------------------------------------------
S11=20261201-00000011; mkrun "$S11" $((NOW - 3600)); : > "$RUNS/$S11/host-started"
rk_out 허용
sc judge --source "$S11" --base "$BASE" --actor 호스트 >/dev/null 2>&1
cat > "$WORK/bin/claude-idle" <<'EOF'
#!/usr/bin/env bash
printf 'idle %s cfg=%s sid=%s notify=%s pipeline=%s\n' "$*" "${CLAUDE_CONFIG_DIR:-}" "${CLAUDE_CODE_SESSION_ID:-}" "${CC_CMDS_SESSION_NOTIFY:-}" "${CC_PIPELINE_RUN_ID:-}" >> "$TEST_LOG"
exit 0
EOF
chmod +x "$WORK/bin/claude-idle"
CC_PIPELINE_RUN_ID=leak CC_CLAUDE_BIN="$WORK/bin/claude-idle" sc session --source "$S11" >/dev/null 2>&1
check "session: 결론 없이 끝나면 시도 1" "$(field "$S11" 시도)/$(field "$S11" '대기 종류')" "1/세션 판단"
check "session: 모드 인자와 세션 id 를 넘긴다" "$(grep -c -- "idle -p /cc-cmds:autopilot --successor $S11 --session-id " "$TEST_LOG")" "1"
check "session: 런의 config-dir 을 CLAUDE_CONFIG_DIR 로, CC_PIPELINE_* 없이" "$(grep '^idle' "$TEST_LOG" | tail -1 | sed 's/.* cfg=\([^ ]*\) .*pipeline=\(.*\)$/\1|\2/')" "$WORK/cfg-a|"
check "session: 자식의 배너를 끈다" "$(grep '^idle' "$TEST_LOG" | tail -1 | sed 's/.* notify=\([^ ]*\) .*/\1/')" "0"
CC_CLAUDE_BIN="$WORK/bin/claude-idle" sc session --source "$S11" >/dev/null 2>&1
check "session: 두 번째 실패면 판정 누락 · 판정 세션 실패" "$(field "$S11" 상태)/$(field "$S11" 사유)" "판정 누락/판정 세션 실패"
check "session: 띄운 자식마다 기동 줄 하나" "$(awk 'END { print NR }' "$SROOT/$S11/session.launches" 2>/dev/null)" "2"
CC_CLAUDE_BIN="$WORK/bin/claude-idle" sc session --source "$S11" >/dev/null 2>&1; rc=$?
check "session: 세션 판단이 아닌 기록에는 띄우지 않고 종료 1" "$rc/$(awk 'END { print NR }' "$SROOT/$S11/session.launches")" "1/2"

S12=20261201-00000012; mkrun "$S12" $((NOW - 3600)); : > "$RUNS/$S12/host-started"
sc judge --source "$S12" --base "$BASE" --actor 호스트 >/dev/null 2>&1
cat > "$WORK/bin/claude-decline" <<EOF
#!/usr/bin/env bash
bash "$SC" judge --source "$S12" --base "$BASE" --actor 호스트 >/dev/null 2>&1
bash "$SC" decline --source "$S12" --ground "$G" >/dev/null 2>&1
EOF
chmod +x "$WORK/bin/claude-decline"
CC_CLAUDE_BIN="$WORK/bin/claude-decline" sc session --source "$S12" >/dev/null 2>&1
check "session: 자식이 decline 으로 반납했으면 그 기록이 결론" "$(field "$S12" 상태)/$(field "$S12" 시도)" "열지 않음/0"

S13=20261201-00000013; mkrun "$S13" $((NOW - 3600)); : > "$RUNS/$S13/host-started"
sc judge --source "$S13" --base "$BASE" --actor 호스트 >/dev/null 2>&1
before=$(maxn "$S13" claim)
CI=true sc session --source "$S13" >/dev/null 2>&1
check "session: CI 에서 CC_CLAUDE_BIN 없이는 CLI 를 부르지 않는다" "$(maxn "$S13" claim)/$(field "$S13" 시도)/$([ -e "$SROOT/$S13/session.log" ] && echo y || echo n)" "$before/0/n"

S14=20261201-00000014; mkrun "$S14" $((NOW - 3600)); : > "$RUNS/$S14/host-started"
sc judge --source "$S14" --base "$BASE" --actor 호스트 >/dev/null 2>&1
cat > "$WORK/bin/claude-freeze" <<EOF
#!/usr/bin/env bash
bash "$SC" judge --source "$S14" --base "$BASE" --actor 호스트 >/dev/null 2>&1
bash "$SC" commit --source "$S14" --successor 20261202-000000d1 >/dev/null 2>&1
EOF
chmod +x "$WORK/bin/claude-freeze"
CC_CLAUDE_BIN="$WORK/bin/claude-freeze" sc session --source "$S14" >/dev/null 2>&1
check "session: 표지를 만들고 끊긴 세션은 열지 않음 · 동결 중단과 후속 id" "$(field "$S14" 상태)/$(field "$S14" 사유)/$(field "$S14" 후속)" "열지 않음/동결 중단/20261202-000000d1"

# A child that gives the claim back with the record unsettled: the record is
# left as it is (no attempt counted), and the launch line is what the host
# tick reads to start no third session.
S17=20261201-00000017; mkrun "$S17" $((NOW - 3600)); : > "$RUNS/$S17/host-started"
rk_out 허용
sc judge --source "$S17" --base "$BASE" --actor 호스트 >/dev/null 2>&1
cat > "$WORK/bin/claude-release" <<EOF
#!/usr/bin/env bash
bash "$SC" judge --source "$S17" --base "$BASE" --actor 호스트 >/dev/null 2>&1
bash "$SC" release --source "$S17" >/dev/null 2>&1
EOF
chmod +x "$WORK/bin/claude-release"
CC_CLAUDE_BIN="$WORK/bin/claude-release" sc session --source "$S17" >/dev/null 2>&1; rc=$?
check "session: 반납한 자식 — 자식이 돌았으니 종료 0" "$rc" "0"
check "session: 반납한 자식 — 기록은 세션 판단, 시도 0 그대로" "$(field "$S17" '대기 종류')/$(field "$S17" 시도)" "세션 판단/0"
check "session: 반납한 자식 — 기동 줄 하나" "$(awk 'END { print NR }' "$SROOT/$S17/session.launches")" "1"

# A child that outlives its time, deaf to TERM: an ignored signal stays ignored
# across exec.
S36=20261201-00000036; mkrun "$S36" $((NOW - 3600)); : > "$RUNS/$S36/host-started"
sc judge --source "$S36" --base "$BASE" --actor 호스트 >/dev/null 2>&1
cat > "$WORK/bin/claude-deaf" <<EOF
#!/usr/bin/env bash
trap '' TERM
printf '%s\n' "\$\$" > "$WORK/deaf.pid"
exec sleep 60
EOF
chmod +x "$WORK/bin/claude-deaf"
SUCCESSOR_SESSION_SECONDS=1 SUCCESSOR_KILL_GRACE_SECONDS=1 CC_CLAUDE_BIN="$WORK/bin/claude-deaf" sc session --source "$S36" >/dev/null 2>&1
check "session: 시간을 넘긴 자식은 끊고 시도로 센다" \
  "$(kill -0 "$(cat "$WORK/deaf.pid")" 2>/dev/null && echo alive || echo dead)/$(field "$S36" 시도)" "dead/1"

S15=20261201-00000015; mkrun "$S15" $((NOW - 3600)); : > "$RUNS/$S15/host-started"
CLAUDE_CODE_SESSION_ID=stranger-15 sc judge --source "$S15" --base "$BASE" --actor 호스트 >/dev/null 2>&1; rc=$?
check "judge 호스트: 선점을 쥐지 않은 세션은 3 이고 아무것도 쓰지 않는다" "$rc/$(maxn "$S15" claim)/$([ -e "$SROOT/$S15/record.json" ] && echo y || echo n)" "3/0/n"

# ---------------------------------------------------------------------------
# scan — a live seat that judged nothing, and one that judged `완료`.
# A run root of its own, so the runs above are not scanned again.
# ---------------------------------------------------------------------------
RUNS2="$WORK/state2/cc-cmds/run"; mkdir -p "$RUNS2"
mkrun2() {
  # mkrun2 <id> <seat session> — a consented run that ended an hour ago, whose
  # seat session is alive.
  local rd="$RUNS2/$1"
  mkdir -p "$rd"
  printf '%s\n' "$BASE/docs/pipeline-run/$1.md" > "$rd/ledger-path"
  printf '%s\n' "$WORK/cfg-a" > "$rd/config-dir"
  printf '# 원장\n' > "$BASE/docs/pipeline-run/$1.md"
  printf '# 매니페스트\n- `재킥오프` | 연쇄 상한=3\n' > "$BASE/docs/pipeline-run/$1.plan.md"
  printf '%s 종료\n' "$(iso $((NOW - 3600)))" > "$rd/done"
  printf '%s\n' "$2" > "$rd/session-lineage"; live_session "$2"
}
pinned() {
  # pinned <id> — the run's pinned copy carries the helper.
  mkdir -p "$RUNS2/$1/plugin/cc-cmds/orchestrator"; : > "$RUNS2/$1/plugin/cc-cmds/orchestrator/successor.sh"
}
wrec() {
  # wrec <id> <wait kind> <refreshed epoch> <look-again epoch or -> — a wait.
  mkdir -p "$SROOT/$1"
  jq -n --arg id "$1" --arg b "$BASE" --arg wk "$2" --arg up "$(iso "$3")" --arg at "$([ "$4" = - ] || iso "$4")" '
    {"schema": "cc-successor v1", "원천": $id, "베이스": $b, "상태": "대기 중", "대기 종류": $wk,
     "다시 볼 시각": (if $at == "" then null else $at end), "담당": "좌석", "세션": "s", "시도": 0,
     "처음 시각": $up, "갱신 시각": $up}' > "$SROOT/$1/record.json"
}
# A scan within two minutes of the last one's end does nothing, so the calls that
# follow each other here at one fixed time take that time away first.
scan2() { rm -f "$SROOT/last-scan"; XDG_STATE_HOME="$WORK/state2" sc scan >/dev/null 2>&1; }
S18=20261201-00000018; mkrun2 "$S18" seat-18; pinned "$S18"
S40=20261201-00000040; mkrun2 "$S40" seat-40
S19=20261201-00000019; mkrun2 "$S19" seat-19
rk_out 금지 "금지선${TAB}L2${TAB}원천 런이 완료 기준을 모두 채웠습니다"
XDG_STATE_HOME="$WORK/state2" CLAUDE_CODE_SESSION_ID=seat-19 sc judge --source "$S19" --actor 좌석 >/dev/null 2>&1; rc=$?
check "judge 좌석 완료: --base 없이 런의 ledger-path 로 판정해 열지 않음" "$rc/$(field "$S19" 상태)" "0/열지 않음"
: > "$TEST_LOG"
SUCCESSOR_SCAN_SECONDS=0 scan2
check "scan: 시간이 다하면 새 런을 시작하지 않고, 훑은 시각은 남긴다" "$(field "$S18" 상태)/$(cat "$SROOT/last-scan")" "/$(iso "$NOW")"
scan2
check "scan: 좌석이 살아 있고 판정이 없으면 판정 누락 · 좌석 생존" "$(field "$S18" 상태)/$(field "$S18" 사유)" "판정 누락/좌석 생존"
check "scan: 좌석 생존 갈래는 rekick 을 부르지 않는다" "$(grep -c "$S18" "$TEST_LOG")" "0"
check "scan: 좌석이 기록한 열지 않음은 그대로" "$(field "$S19" 상태)/$(field "$S19" 사유 | cut -f2)" "열지 않음/L2"
check "scan: 기록을 모르는 버전으로 시작한 런은 좌석이 살아 있으면 건드리지 않고, 보고가 그렇게 적는다" \
  "$([ -e "$SROOT/$S40/record.json" ] && echo y || echo n)/$(XDG_STATE_HOME="$WORK/state2" sc report "$BASE/docs/pipeline-run/$S40.md" "$S40" 2>/dev/null)" \
  "n/후속 판정: 대상 아님 — 이 판정을 모르는 버전으로 시작함"
CC_CMDS_ATTENTION_ROOT="$WORK/no-spool" scan2
check "scan: 그런 런은 좌석 생존을 모를 때도 건드리지 않는다" "$([ -e "$SROOT/$S40/record.json" ] && echo y || echo n)" "n"
rm -f "$CC_CMDS_ATTENTION_ROOT/status/seat-40.json"
scan2
check "scan: 좌석이 사라지면 그런 런도 판정한다" "$(field "$S40" 상태)" "열지 않음"

# The waits a seat left: refreshed lately, gone stale beside a live seat, and
# with no seat at all.
S41=20261201-00000041; mkrun2 "$S41" seat-41; pinned "$S41"; wrec "$S41" '종료 정착' $((NOW - 60)) -
S42=20261201-00000042; mkrun2 "$S42" seat-42; pinned "$S42"; wrec "$S42" '종료 정착' $((NOW - 3000)) -
S43=20261201-00000043; mkrun2 "$S43" gone-43; : > "$RUNS2/$S43/host-started"; wrec "$S43" '종료 정착' $((NOW - 60)) -
S44=20261201-00000044; mkrun2 "$S44" gone-44; : > "$RUNS2/$S44/host-started"; wrec "$S44" '시작 하한' $((NOW - 60)) $((NOW + 600))
S45=20261201-00000045; mkrun2 "$S45" gone-45; : > "$RUNS2/$S45/host-started"; wrec "$S45" '시작 하한' $((NOW - 900)) $((NOW - 1))
S46=20261201-00000046; mkrun2 "$S46" gone-46; : > "$RUNS2/$S46/host-started"; wrec "$S46" '세션 판단' $((NOW - 60)) -
printf 'a\t1\nb\t2\n' > "$SROOT/$S46/session.launches"
S47=20261201-00000047; mkrun2 "$S47" gone-47; : > "$RUNS2/$S47/host-started"; wrec "$S47" '세션 판단' $((NOW - 60)) -
printf 'a\t1\n' > "$SROOT/$S47/session.launches"
scan2
check "scan: 갱신 중인 좌석의 대기는 그대로 두고 끊긴 대기는 판정 누락 · 대기 끊김" \
  "$(field "$S41" 상태)|$(field "$S42" 상태)/$(field "$S42" 사유)" "대기 중|판정 누락/대기 끊김"
check "scan: 좌석 없는 종료 정착은 다시 판정한다" "$(field "$S43" 상태)" "열지 않음"
check "scan: 시작 하한은 다시 볼 시각이 지나야 다시 판정한다" "$(field "$S44" 상태)/$(field "$S45" 상태)" "대기 중/열지 않음"
check "scan: 세션을 두 번 띄우고도 세션 판단이면 판정 누락 · 판정 세션 실패, 한 번이면 그대로" \
  "$(field "$S46" 상태)/$(field "$S46" 사유)|$(field "$S47" 상태)" "판정 누락/판정 세션 실패|대기 중"

# The cap on re-kickoff judgments, and the order: the one left alone the longest
# first. A run root of its own.
RUNS2="$WORK/state3/cc-cmds/run"; mkdir -p "$RUNS2"
for i in 1 2 3; do
  mkrun2 "20261203-0000000$i" "gone-o$i"; : > "$RUNS2/20261203-0000000$i/host-started"
  printf '%s 종료\n' "$(iso $((NOW - 3000 - i * 100)))" > "$RUNS2/20261203-0000000$i/done"
done
wrec 20261203-00000001 '종료 정착' $((NOW - 9000)) -
: > "$TEST_LOG"; rm -f "$SROOT/last-scan"
SUCCESSOR_SCAN_JUDGE_MAX=2 XDG_STATE_HOME="$WORK/state3" sc scan >/dev/null 2>&1
check "scan: 갱신 시각(기록이 없으면 끝난 시각)이 이른 순서로 상한까지만 판정한다" \
  "$(sed -n 's/^rekick judge --prev \([^ ]*\) .*/\1/p' "$TEST_LOG" | tr '\n' ' ')" "20261203-00000001 20261203-00000003 "
: > "$FLEET_PACE_ROOT/successor.off"; rm -f "$SROOT/last-scan"
XDG_STATE_HOME="$WORK/state3" sc scan >/dev/null 2>&1
check "scan: 스위치로 꺼진 호출은 훑은 시각을 쓰지 않는다" "$([ -e "$SROOT/last-scan" ] && echo y || echo n)" "n"
rm -f "$FLEET_PACE_ROOT/successor.off"
XDG_STATE_HOME="$WORK/state3" sc scan >/dev/null 2>&1
check "scan: 남은 런은 다음 scan 이 판정한다" "$(field 20261203-00000002 상태)" "열지 않음"

# Runs whose judgment keeps failing leave no record, and do not stand before the
# others on every scan.
RUNS2="$WORK/state4/cc-cmds/run"; mkdir -p "$RUNS2"
for i in 1 2 3; do
  mkrun2 "20261204-0000000$i" "gone-p$i"; : > "$RUNS2/20261204-0000000$i/host-started"
  printf '%s 종료\n' "$(iso $((NOW - 4000 + i * 100)))" > "$RUNS2/20261204-0000000$i/done"
done
: > "$TEST_LOG"; rm -f "$SROOT/last-scan"
for i in 1 2; do
  TEST_RK_RC=1 SUCCESSOR_NOW_EPOCH=$((NOW + i * 120)) SUCCESSOR_SCAN_JUDGE_MAX=2 XDG_STATE_HOME="$WORK/state4" sc scan >/dev/null 2>&1
done
check "scan: 판정이 기록 없이 실패한 런은 다음 scan 에서 다른 런 뒤에 선다" \
  "$(sed -n 's/^rekick judge --prev 20261204-0000000\([^ ]*\) .*/\1/p' "$TEST_LOG" | tr '\n' ' ')" "1 2 3 1 "

# ---------------------------------------------------------------------------
# scan — one at a time on the host, not again within two minutes, and not a run
# whose files say it is settled.
# ---------------------------------------------------------------------------
RUNS2="$WORK/state5/cc-cmds/run"; mkdir -p "$RUNS2"
scan5() { XDG_STATE_HOME="$WORK/state5" sc scan >/dev/null 2>&1; }
judged() { sed -n 's/^rekick judge --prev \([^ ]*\) .*/\1/p' "$TEST_LOG" | tr '\n' ' '; }
run5() { mkrun2 "$1" "gone-$1"; : > "$RUNS2/$1/host-started"; mkdir -p "$RUNS2/$1/log"; }
aged() { touch -t 202601010000 "$@"; }   # past the two seconds a skip record waits
# Not past them, however long the lines before the scan took: the time is ahead.
just_changed() { touch -t 203801010000 "$@"; }

check "scan: 최근성 간격은 파견 주기와 같다" \
  "$(sed -n 's/^SC_SCAN_INTERVAL=\([0-9]*\).*/\1/p' "$SC")" \
  "$(sed -n 's/^readonly FLEET_DISPATCH_START_INTERVAL=\([0-9]*\).*/\1/p' "$ORCH/fleet.sh")"

U1=20261205-00000001; run5 "$U1"
: > "$TEST_LOG"
iso $((NOW - 119)) > "$SROOT/last-scan"; scan5
check "scan: 직전 스캔이 간격 안에 끝났으면 판정하지 않고 시각도 그대로 둔다" "$(judged)|$(cat "$SROOT/last-scan")" "|$(iso $((NOW - 119)))"
iso $((NOW + 60)) > "$SROOT/last-scan"; scan5
check "scan: 앞선 시각은 최근으로 읽지 않는다" "$(judged)" "$U1 "
U2=20261205-00000002; run5 "$U2"
printf '판독 불가\n' > "$SROOT/last-scan"; scan5
check "scan: 읽을 수 없는 시각은 최근으로 읽지 않는다" "$(judged)" "$U1 $U2 "

# The lock: a live holder, a dead one, and one that never wrote its owner line.
fp_of() { ( . "$FX/liveness.sh"; cc_proc_fingerprint "$1" ) 2>/dev/null; }
U3=20261205-00000003; run5 "$U3"
: > "$TEST_LOG"; rm -f "$SROOT/last-scan"
mkdir "$SROOT/scan.lock"; printf '%s %s\n' "$$" "$(fp_of "$$")" > "$SROOT/scan.lock/owner"
scan5; rc=$?
check "scan: 살아 있는 스캔이 있으면 0 으로 끝나고 아무것도 하지 않는다" \
  "$rc/$(judged)/$([ -e "$SROOT/last-scan" ] && echo y || echo n)/$([ -e "$SROOT/scan.lock/owner" ] && echo 락)" "0//n/락"
printf '%s %s\n' "$$" "Thu Jan 1 00:00:00 1970" > "$SROOT/scan.lock/owner"
scan5
check "scan: 보유자가 죽은 락은 다음 스캔이 이어받고, 끝나면 락이 없다" \
  "$(judged)/$([ -e "$SROOT/scan.lock" ] && echo y || echo n)" "$U3 /n"
U4=20261205-00000004; run5 "$U4"
: > "$TEST_LOG"; rm -f "$SROOT/last-scan"; mkdir "$SROOT/scan.lock"
scan5
check "scan: 주인 줄이 아직 없는 새 락은 건드리지 않는다" "$(judged)/$([ -e "$SROOT/scan.lock" ] && echo y || echo n)" "/y"
aged "$SROOT/scan.lock"
scan5
check "scan: 주인 줄 없이 묵은 락은 이어받는다" "$(judged)/$([ -e "$SROOT/scan.lock" ] && echo y || echo n)" "$U4 /n"

# Scans called together: the one that holds the lock is kept inside its judgment
# until the others have returned.
U5=20261205-00000005; run5 "$U5"
: > "$TEST_LOG"; rm -f "$SROOT/last-scan" "$WORK/scan-go"
TEST_RK_HOLD="$WORK/scan-go" scan5 & held=$!
wait_until grep -q "$U5" "$TEST_LOG"
scan5 & a=$!
scan5 & b=$!
wait "$a"; ra=$?; wait "$b"; rb=$?
n=$(judged)
: > "$WORK/scan-go"; wait "$held"
check "scan: 함께 부른 스캔 가운데 하나만 돌고 나머지는 0 으로 끝난다" "$ra/$rb/$n/$(judged)" "0/0/$U5 /$U5 "

# The skip record.
U6=20261205-00000006; run5 "$U6"          # ended before the application time
U7=20261205-00000007; run5 "$U7"          # no consent row
U8=20261205-00000008; run5 "$U8"; wrec "$U8" '시작 하한' $((NOW - 60)) $((NOW + 600))
U9=20261205-00000009; run5 "$U9"; rmdir "$RUNS2/$U9/log"; printf '# 매니페스트\n' > "$BASE/docs/pipeline-run/$U9.plan.md"
UA=20261205-0000000a; run5 "$UA"; mkdir -p "$SROOT/$UA"; printf '{"schema": "cc-successor v9", "상태": "열었음"}\n' > "$SROOT/$UA/record.json"
printf '2020-01-01T00:00:00Z 종료\n' > "$RUNS2/$U6/done"
printf '# 매니페스트\n' > "$BASE/docs/pipeline-run/$U7.plan.md"
skips() { ( cd "$RUNS2" && ls -d ./*/log/successor-scan.skip 2>/dev/null ) | sed 's|^\./[0-9]*-0000000\([^/]*\)/.*|\1|' | tr '\n' ' '; }
rescan() { rm -f "$SROOT/last-scan"; scan5; }
rm -f "$RUNS2"/*/log/successor-scan.skip
just_changed "$RUNS2"/*/done
rescan
check "scan: 방금 바뀐 파일이 있는 런에는 건너뜀 기록을 쓰지 않는다" "$(skips)" ""
aged "$SROOT/applied-at" "$RUNS2"/*/done "$RUNS2"/*/ledger-path "$BASE"/docs/pipeline-run/20261205-*.plan.md "$SROOT"/20261205-*/record.json
dir_time() { date -u -r "$1" +%s; }
aged "$RUNS2/$U6"; before=$(dir_time "$RUNS2/$U6")
rescan
check "scan: 건너뜀 기록은 상태가 정해진 런과 적용 전에 끝났거나 동의 행이 없는 런에만 쓴다" "$(skips)" "1 2 3 4 5 6 7 "
check "scan: 건너뜀 기록은 런 디렉터리의 수정 시각을 바꾸지 않는다" "$(dir_time "$RUNS2/$U6")" "$before"
# A skipped run is not read: with its record emptied and its size and time put
# back, a scan that read it would judge the run.
blank() {
  # blank <file> — as many spaces, at the same time.
  local n t; n=$(wc -c < "$1" | tr -d ' '); t="$WORK/blank.ref"
  touch -r "$1" "$t"; printf "%${n}s" '' > "$1"; touch -r "$t" "$1"
}
cp -p "$SROOT/$U1/record.json" "$WORK/u1.record"
blank "$SROOT/$U1/record.json"
: > "$TEST_LOG"; rescan
check "scan: 건너뜀 기록이 맞는 런은 읽지 않는다" "$(judged)" ""
rm -f "$SROOT/$U1/record.json" "$SROOT/$U1"/claim.* "$SROOT/$U1"/release.*
printf '# 매니페스트\n- `재킥오프` | 연쇄 상한=3\n' > "$BASE/docs/pipeline-run/$U7.plan.md"
printf '%s 종료\n' "$(iso $((NOW - 3000)))" > "$RUNS2/$U6/done"
: > "$TEST_LOG"; rescan
check "scan: 건너뛰던 런의 기록·매니페스트·done 이 바뀌면 다시 판정한다" "$(judged | tr ' ' '\n' | sort | tr '\n' ' ')" "$U1 $U6 $U7 "
printf '%s\t/x\n' '1 1' > "$RUNS2/$U2/log/successor-scan.skip"
rm -f "$SROOT/$U2/record.json" "$SROOT/$U2"/claim.* "$SROOT/$U2"/release.*
: > "$TEST_LOG"; rescan
check "scan: 덜 쓰인 건너뜀 기록은 없는 것으로 친다" "$(judged)" "$U2 "
: > "$TEST_LOG"; rm -f "$SROOT/last-scan"
SUCCESSOR_NOW_EPOCH=$((NOW + 700)) scan5
check "scan: 대기 중인 런은 파일이 그대로여도 스캔마다 다시 판정한다" "$(judged)" "$U8 "

# ---------------------------------------------------------------------------
# pending — order and cut.
# ---------------------------------------------------------------------------
PB="$WORK/pbase"; mkdir -p "$PB/docs/pipeline-run"
prec() {
  # prec <id> <first epoch> <state> <wait> <reason>
  mkdir -p "$SROOT/$1"
  jq -n --arg id "$1" --arg b "$PB" --arg st "$3" --arg wk "$4" --arg why "$5" \
    --arg first "$(iso "$2")" --arg up "$(iso $((NOW - 60)))" '
    {"schema": "cc-successor v1", "원천": $id, "원장": ($b + "/docs/pipeline-run/" + $id + ".md"),
     "매니페스트": ($b + "/docs/pipeline-run/" + $id + ".plan.md"), "베이스": $b, "상태": $st,
     "대기 종류": (if $wk == "" then null else $wk end), "다시 볼 시각": null, "담당": "호스트",
     "세션": "s", "사유": (if $why == "" then null else $why end), "근거": null,
     "질문": (if $wk == "사람 답" then [{"종류": "a", "키": "k", "질문": "물음"}] else null end),
     "후속": null, "기동": null, "시도": 0, "처음 시각": $first, "갱신 시각": $up}' > "$SROOT/$1/record.json"
}
prec 20261210-000000a1 $((NOW - 5000)) '열지 않음' '' "금지선${TAB}L9${TAB}진전 없음"
prec 20261210-000000a2 $((NOW - 4000)) '대기 중' '사람 답' ''
prec 20261210-000000a3 $((NOW - 3000)) '판정 누락' '' '좌석 생존'
prec 20261210-000000a4 $((NOW - 2000)) '판정 누락' '' '대기 끊김'
prec 20261210-000000a5 $((NOW - 1000)) '열지 않음' '' "금지선${TAB}L3${TAB}포기"
prec 20261210-000000a6 $((NOW - 20 * 86400)) '판정 누락' '' '좌석 생존'
out=$(sc pending --base "$PB" 2>/dev/null)
check "pending: 판정 누락(최근 먼저) → 사람 답 → 나머지, 포기·오래된 것 제외" "$(printf '%s\n' "$out" | sed 's/^- \([^ ]*\) .*/\1/' | tr '\n' ' ')" \
  "20261210-000000a4 20261210-000000a3 20261210-000000a2 20261210-000000a1 "
prec 20261210-000000a7 $((NOW - 900)) '대기 중' '사람 답' ''
prec 20261210-000000a8 $((NOW - 800)) '판정 누락' '' '좌석 생존'
out=$(sc pending --base "$PB" 2>/dev/null)
check "pending: 다섯 건을 넘으면 네 건과 외 n건" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')/$(printf '%s\n' "$out" | tail -1)" "5/외 2건"
check "pending: 다른 베이스의 기록은 보이지 않는다" "$(sc pending --base "$WORK/other" 2>/dev/null | wc -l | tr -d ' ')" "0"

# ---------------------------------------------------------------------------
# followup — the run to re-kick instead of a source whose follow-up started,
# and the tail `pending` puts on the line of such a source.
# ---------------------------------------------------------------------------
FB="$WORK/fbase"; mkdir -p "$FB/docs/pipeline-run"
fup() { sc followup --source "$1" --base "${2:-$FB}" 2>/dev/null; printf '%s' "$?"; }
mark() {  # mark <run> <n> <follow-up> — that run's n-th commit marker
  mkdir -p "$SROOT/$1"
  printf '후속\t%s\n행위자\t사람\n세션\tp\n' "$3" > "$SROOT/$1/commit.$2"
}
begun() { printf -- '- `교대 기동` | 서수=1\n' > "${2:-$FB}/docs/pipeline-run/$1.md"; }
F1=20261211-000000f1; F2=20261211-000000f2; F3=20261211-000000f3
check "followup: 개설 표지가 없으면 빈 출력과 0" "$(fup "$F1")" "0"
mark "$F1" 1 "$F2"
check "followup: 표지는 있으나 기동되지 않은 후속은 이름 대지 않는다" "$(fup "$F1")" "0"
begun "$F2"
check "followup: 기동된 후속 하나면 다음과 마지막이 같다" "$(fup "$F1")" "$F2$TAB$F2
0"
mark "$F1" 2 20261211-000000ff
check "followup: 더 새 표지의 후속이 기동되지 않았으면 기동된 것을 이름 댄다" "$(fup "$F1")" "$F2$TAB$F2
0"
mark "$F2" 1 "$F3"; begun "$F3"
check "followup: 두 단이면 바로 다음 후속과 마지막 런" "$(fup "$F1")" "$F2$TAB$F3
0"
mark "$F3" 1 "$F1"; begun "$F1"
check "followup: 이미 지난 런을 만나면 그 앞에서 멈춘다" "$(fup "$F1")" "$F2$TAB$F3
0"
rm -f "$SROOT/$F3/commit.1" "$FB/docs/pipeline-run/$F1.md"

# The last run stands under another base, which the middle run's ledger-path names.
FB2="$WORK/fbase2"; mkdir -p "$FB2/docs/pipeline-run" "$RUNS/$F2"
rm -f "$FB/docs/pipeline-run/$F3.md"; begun "$F3" "$FB2"
check "followup: 이 베이스에 원장이 없는 후속은 기동된 것이 아니다" "$(fup "$F1")" "$F2$TAB$F2
0"
begun "$F2" "$FB2"; printf '%s\n' "$FB2/docs/pipeline-run/$F2.md" > "$RUNS/$F2/ledger-path"
check "followup: 다음 단은 그 후속의 ledger-path 가 가리키는 베이스에서 찾는다" "$(fup "$F1")" "$F2$TAB$F3
0"
rm -rf "${RUNS:?}/$F2"; rm -f "$FB2/docs/pipeline-run/"*.md; begun "$F3"

check "followup: applied-at 을 만들지 않는다" \
  "$(FLEET_PACE_ROOT="$WORK/pace-none" fup "$F1")/$([ -e "$WORK/pace-none" ] && echo y || echo n)" "0/n"
rk_out 허용
out=$(CLAUDE_CODE_SESSION_ID=person-f1 sc judge --source "$F1" --base "$FB" --actor 사람 >/dev/null 2>&1
      CLAUDE_CODE_SESSION_ID=person-f1 sc commit --source "$F1" --successor 20261211-000000fe --base "$FB" 2>&1; printf '%s' "$?")
check "commit 사람: 기동된 후속이 있을 때의 거절 문구와 종료 코드" "$out" \
  "successor.sh: 앞 개설 표지의 후속 $F2 이 이미 기동됐다 — 새 표지를 만들지 않는다
3"

PB=$FB
prec "$F1" $((NOW - 700)) '판정 누락' '' '좌석 생존'
prec 20261211-000000f9 $((NOW - 600)) '대기 중' '사람 답' ''
check "pending: 기동된 후속이 있는 원천의 줄에만 다시 열 마지막 런을 붙이고 순서는 그대로다" \
  "$(sc pending --base "$FB" 2>/dev/null)" \
  "- $F1 — 판정 누락 — 좌석 생존 · 다시 열려면 「다시 ${F3}」
- 20261211-000000f9 — 대기 중 — 사람 답 · 물음"
check "report: 다시 열 런을 붙이지 않는다" "$(sc report "$FB/docs/pipeline-run/$F1.md" "$F1" 2>/dev/null)" \
  "후속 판정: 판정 누락 — 좌석 생존"

# A source with a run directory and no record is listed by the second pass.
rm -f "$SROOT/$F1/record.json" "$SROOT/20261211-000000f9/record.json"
mkdir -p "$RUNS/$F1"; printf '%s\n' "$FB/docs/pipeline-run/$F1.md" > "$RUNS/$F1/ledger-path"
printf '%s 종료\n' "$(iso $((NOW - 3600)))" > "$RUNS/$F1/done"
printf '# 매니페스트\n- `재킥오프` | 연쇄 상한=3\n' > "$FB/docs/pipeline-run/$F1.plan.md"
case "$(sc pending --base "$FB" 2>/dev/null)" in
  "- $F1 — 판정 누락 — 판정 기록 없음"*" · 다시 열려면 「다시 ${F3}」") ok "pending: 기록 없는 원천의 줄에도 다시 열 마지막 런을 붙인다" ;;
  *) bad "pending: 기록 없는 원천의 줄에도 다시 열 마지막 런을 붙인다" "$(sc pending --base "$FB" 2>/dev/null)" ;;
esac

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = "0" ]
