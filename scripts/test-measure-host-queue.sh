#!/usr/bin/env bash
# Test scripts/measure-host-queue.py against synthetic start records built under
# a mktemp directory.
#
# Nothing here reads the queue of this host: the script takes the queue
# directory as a required argument. Every expected value is counted by hand from
# the records written below; the comments beside them give the figures.
#
# Usage: bash scripts/test-measure-host-queue.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
measure="$script_dir/measure-host-queue.py"

failures=0
passed=0

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 — got '$2', want '$3'"; fi; }
has_line() {
  if grep -qxF -- "$2" "$tmp/out.md"; then pass "$1"; else fail "$1 — missing line: $2"; fi
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-measure-host-queue.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

q="$tmp/queue"
mkdir -p "$q/starts"

# The period is [2026-11-30T00:00:00Z, 2026-12-02T00:00:00Z).
S=1795996800
U=1796169600
NOV="$q/starts/202611.tsv"
DEC="$q/starts/202612.tsv"
JAN="$q/starts/202701.tsv"
OURS=Nharu/cc-cmds

# rec <file> <event> <request time> <wait> [light] [kind] [repo] [place] [reason]
rec() {
  local place=맥
  [ "$2" = 시작 ] || place=-
  printf 'v1\t%s\t%s\t%s\t%s\t-\t4\t%s\t%s\t%s\tabc\t%s\t-\n' \
    "$2" "$(($3 + $4))" "$3" "${8:-$place}" "${5:-0}" "${6:-무인}" "${7:-$OURS}" "${9:--}" >> "$1"
}

# Heavy runs of the period, ours: starts after 0, 100, 600 and 601 seconds, a
# late 포기 after 1000 and two early ones after 30 and 600. The first is on the
# period's first second, the 601 one is asked in November and starts in December,
# and the 100 one is asked on the last second.
rec "$NOV" 시작 "$S" 0
rec "$DEC" 시작 $((U - 1)) 100
rec "$NOV" 시작 $((S + 10)) 600 0 대화형
rec "$DEC" 시작 $((S + 86399)) 601
rec "$NOV" 포기 $((S + 20)) 1000
rec "$NOV" 포기 $((S + 30)) 30
rec "$NOV" 포기 $((S + 40)) 600
# Another repository: a start on another place with a reason, one after a month's
# end that is far behind the period, and one with no repository name.
rec "$NOV" 시작 $((S + 50)) 10 0 무인 Acme/app 스팟 '큐 대기'
rec "$JAN" 시작 $((U - 2)) 2678400 0 무인 Acme/app
rec "$NOV" 시작 $((S + 60)) 20 0 무인 -
# CI jobs: one light and one heavy; only as CI jobs.
rec "$NOV" 시작 $((S + 70)) 60 1 ci
rec "$NOV" 시작 $((S + 80)) 700 0 ci Acme/app
# Light runs: a start and an early 포기.
rec "$NOV" 시작 $((S + 90)) 5 1
rec "$NOV" 포기 $((S + 95)) 7 1
# Outside the period: the second before it and its end.
rec "$NOV" 시작 $((S - 1)) 5
rec "$DEC" 시작 "$U" 5
# A month before the period's is not read at all, nor is a file of another name.
printf 'v9\tx\n' > "$q/starts/202610.tsv"
printf 'v9\tx\n' > "$q/starts/202611.tsv.bak"
# Two unknown versions and six malformed lines.
{
  printf 'v2\t시작\t%s\t%s\n' "$S" "$S"
  printf '\n'
  printf 'v1\t시작\t%s\t%s\t맥\n' "$S" "$S"
  printf 'v1\t끝\t%s\t%s\t맥\t-\t4\t0\t무인\t-\tabc\t-\t-\n' "$S" "$S"
  printf 'v1\t시작\tx\t%s\t맥\t-\t4\t0\t무인\t-\tabc\t-\t-\n' "$S"
  printf 'v1\t시작\t%s\t-\t맥\t-\t4\t0\t무인\t-\tabc\t-\t-\n' "$S"
  printf 'v1\t시작\t%s\t%s\t맥\t-\t4\t2\t무인\t-\tabc\t-\t-\n' "$S" "$S"
  printf 'v1\t시작\t%s\t%s\t맥\t-\t4\t0\t무인\t-\tabc\t-\t-\t-\n' "$S" "$S"
} >> "$NOV"

run_measure() {
  python3 "$measure" --queue-dir "$q" --since 2026-11-30T00:00:00Z --until 2026-12-02T00:00:00Z "$@"
}

run_measure > "$tmp/out.md" 2> "$tmp/err.txt"
check "exit code 0" "$?" "0"
check "nothing on stderr" "$(cat "$tmp/err.txt")" ""
if grep -qE '^## 호스트 큐 대기 \([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\)$' "$tmp/out.md"; then
  pass "title line"
else
  fail "title line"
fi
has_line "period line" "기간: 2026-11-30T00:00:00Z ~ 2026-12-02T00:00:00Z (요청 시각 기준)"

# ---- heavy runs ----------------------------------------------------------------
# Ours: 7 requests, denominator 5 (0, 100, 600, 601, 1000), 3 in time -> 60%;
# median 600, p90 = 5th of 5 = 1000. Whole: 10 requests, denominator 8 (0, 10,
# 20, 100, 600, 601, 1000, 2678400), 5 in time -> 62.5% -> 63%; median 350, p90 =
# 8th of 8 = 2678400.
has_line "heavy header" "| 범위 | 요청 수 | 10분 안 시작 | 대기 중앙값 / 상위 10% | 10분 넘겨 포기 | 10분 안 포기(비율에서 뺌) |"
has_line "heavy, whole" "| 전체 | 10 | 63% (5/8) | 5분 50초 / 44640분 0초 | 1 | 2 |"
has_line "heavy, ours (600 in time, 601 late, 포기 on both sides)" "| $OURS | 7 | 60% (3/5) | 10분 0초 / 16분 40초 | 1 | 2 |"

# ---- runs out of the ratio -----------------------------------------------------
has_line "CI jobs, whole (a light one too)" "| CI 잡 | 전체 | 2 | 50% (1/2) | 6분 20초 / 11분 40초 | 0 | 0 |"
has_line "CI jobs, ours" "| CI 잡 | $OURS | 1 | 100% (1/1) | 1분 0초 / 1분 0초 | 0 | 0 |"
has_line "light runs, whole (no CI job)" "| 가벼운 실행 | 전체 | 2 | 100% (1/1) | 0분 5초 / 0분 5초 | 0 | 1 |"
has_line "light runs, ours" "| 가벼운 실행 | $OURS | 2 | 100% (1/1) | 0분 5초 / 0분 5초 | 0 | 1 |"

# ---- places and reasons --------------------------------------------------------
# The starts of heavy runs: 7 in all, 4 of ours.
has_line "place, whole, 맥" "| 전체 | 장소 | 맥 | 6 |"
has_line "place, whole, 스팟" "| 전체 | 장소 | 스팟 | 1 |"
has_line "reason, whole, none" "| 전체 | 사유 | - | 6 |"
has_line "reason, whole, named" "| 전체 | 사유 | 큐 대기 | 1 |"
has_line "place, ours" "| $OURS | 장소 | 맥 | 4 |"
has_line "reason, ours" "| $OURS | 사유 | - | 4 |"
has_line "no unregistered run among the 7 heavy starts" "미등록 비율: 0/7 (0%)"

# ---- not counted ---------------------------------------------------------------
has_line "not counted" "- 모르는 버전 2줄 · 형식이 맞지 않는 줄 6줄"
has_line "waiting requests" "- 아직 기다리는 요청은 줄이 없어 세지 않음"

# ---- another repository, an offset time ----------------------------------------
# Acme/app: waits 10 and 2678400 -> median 1339205 s = 22320분 5초.
python3 "$measure" --queue-dir "$q" --since 2026-11-30T09:00:00+09:00 --until 2026-12-02T00:00:00 --repo Acme/app > "$tmp/out.md"
has_line "--repo names the second row" "| Acme/app | 2 | 50% (1/2) | 22320분 5초 / 44640분 0초 | 0 | 0 |"
has_line "a time with an offset is read in UTC" "기간: 2026-11-30T00:00:00Z ~ 2026-12-02T00:00:00Z (요청 시각 기준)"

# ---- a request that queued again after giving up --------------------------------
# trec <event> <request time> <wait> [key] [kind] [repo]
trec() {
  printf 'v1\t%s\t%s\t%s\t-\t-\t4\t0\t%s\t%s\t%s\t-\t-\n' "$1" "$(($2 + $3))" "$2" "${5:-무인}" "${6:-$OURS}" "${4:-k}" >> "$f"
}
again() {
  mkdir -p "$tmp/$1/starts"
  f="$tmp/$1/starts/202611.tsv"
}
heavy_of() {
  python3 "$measure" --queue-dir "$tmp/$1" --since 2026-11-30T00:00:00Z --until 2026-12-02T00:00:00Z > "$tmp/out.md"
}

# Cut after 540, 1100 and 1200 seconds, started after 1300: one request, late.
again rounds
trec 포기 "$S" 540
trec 포기 "$S" 1100
trec 포기 "$S" 1200
trec 시작 "$S" 1300
heavy_of rounds
has_line "rounds cut, then a start: one request" "| 전체 | 1 | 0% (0/1) | 21분 40초 / 21분 40초 | 0 | 0 |"
# Never started: the last round alone, which a file read later may hold.
again gaveup
f="$tmp/gaveup/starts/202612.tsv" trec 포기 "$S" 1100
trec 포기 "$S" 540
heavy_of gaveup
has_line "rounds cut and no start: the last one" "| 전체 | 1 | 0% (0/1) | 18분 20초 / 18분 20초 | 1 | 0 |"
# Nothing is left out: another key, kind, repository or request time, a key of
# `-`, and two starts of one request. 8 give-ups of 700 seconds and 2 starts of 10.
again apart
trec 포기 "$S" 700
trec 포기 "$S" 700 other
trec 포기 "$S" 700 k 대화형
trec 포기 "$S" 700 k 무인 Acme/app
trec 포기 $((S + 1)) 700
trec 포기 $((S + 2)) 700 -
trec 포기 $((S + 2)) 700 -
trec 포기 $((S + 2)) 700 -
trec 시작 $((S + 3)) 10
trec 시작 $((S + 3)) 10
heavy_of apart
has_line "lines of different requests are all counted" "| 전체 | 10 | 20% (2/10) | 11분 40초 / 11분 40초 | 8 | 0 |"
# Two lines of one request at one time: the later line says how it ended.
again givefirst
trec 포기 "$S" 700
trec 시작 "$S" 700
heavy_of givefirst
has_line "at one time, a give-up before the start is left out" "| 전체 | 1 | 0% (0/1) | 11분 40초 / 11분 40초 | 0 | 0 |"
again startfirst
trec 시작 "$S" 700
trec 포기 "$S" 700
heavy_of startfirst
has_line "at one time, a give-up after the start is counted" "| 전체 | 2 | 0% (0/2) | 11분 40초 / 11분 40초 | 1 | 0 |"

# ---- the 90th percentile is not the longest wait ---------------------------------
# 20 starts after 10, 20 ... 200 seconds: median 105, p90 = 18th of 20 = 180.
again spread
i=1
while [ "$i" -le 20 ]; do
  trec 시작 $((S + i)) $((i * 10)) "k$i"
  i=$((i + 1))
done
heavy_of spread
has_line "p90 of 20 waits is the 18th" "| 전체 | 20 | 100% (20/20) | 1분 45초 / 3분 0초 | 0 | 0 |"

# ---- no records ----------------------------------------------------------------
mkdir -p "$tmp/none" "$tmp/empty/starts"
for d in none empty; do
  python3 "$measure" --queue-dir "$tmp/$d" --since 2026-11-30T00:00:00Z > "$tmp/out.md" 2> "$tmp/err.txt"
  check "$d: exit code 0" "$?" "0"
  check "$d: nothing on stderr" "$(cat "$tmp/err.txt")" ""
  has_line "$d: heavy row" "| 전체 | 0 | 없음 | 없음 | 0 | 0 |"
  has_line "$d: place row" "| 전체 | 장소 | 없음 | 0 |"
  has_line "$d: unregistered runs" "미등록 비율: 0/0 (없음)"
  has_line "$d: not counted" "- 모르는 버전 0줄 · 형식이 맞지 않는 줄 0줄"
done

# ---- without the spot arguments ------------------------------------------------
# The two new sections come after the four there were, and hold no value.
run_measure > "$tmp/out.md"
check "section order" "$(grep '^### ' "$tmp/out.md")" "### 무거운 실행
### 비율에 넣지 않은 실행
### 무거운 실행이 시작한 장소와 배치 사유
### 세지 않은 것
### 월 상한 때문에 맥에서 돈 무거운 실행
### 스팟 비용과 도장"
has_line "no --spot-usage-dir: no cost" "| 스팟 비용 (UTC 2026-12) | 없음 |"
has_line "no --stamp-dir: no stamp count" "| 기간 안 스팟 도장 수 | 없음 |"
has_line "no run under the monthly cap" "| 전체 | 0 | 없음 | 없음 |"

# ---- spot cost -----------------------------------------------------------------
# use <file> <run digit> <reserved> <final> <state>; a run id is 32 times the digit.
use() {
  printf 'v1\t%s\t%s\ti-0a1b\tc7i.xlarge\t%s\t-\t0.1000\t%s\t%s\t%s\n' \
    "$(printf '%032d' 0 | tr 0 "$2")" "$OURS" "$S" "$3" "$4" "$5" >> "$1"
}
cost_of() {
  run_measure --spot-usage-dir "$@" > "$tmp/out.md" 2> "$tmp/err.txt"
}
# Four runs: 0.0321 final, 0.1500 reserved, 0.0000 final, 0.1500 reserved (lost)
# -> 0.3321, two of them by the reserved cost. November holds one run of 0.0700.
u="$tmp/usage"
mkdir -p "$u"
use "$u/202612.tsv" a 0.1500 - 예약
use "$u/202612.tsv" b 0.1500 - 예약
use "$u/202612.tsv" a 0.1500 - 실행중
use "$u/202612.tsv" c 0.1500 - 예약
use "$u/202612.tsv" a 0.1500 0.0321 완료
use "$u/202612.tsv" c 0.1500 0.0000 기동실패
use "$u/202612.tsv" d 0.1500 - 예약
use "$u/202612.tsv" d 0.1500 - 유실
use "$u/202611.tsv" e 0.1500 0.0700 완료
cost_of "$u"
check "spot cost: exit code 0" "$?" "0"
has_line "spot cost: the last line of a run, the reserved cost without a final one" \
  "| 스팟 비용 (UTC 2026-12) | 0.3321 USD (실행 4개 · 예약값으로 센 것 2개) |"
cost_of "$u" --until 2026-12-01T00:00:00Z
has_line "spot cost: the first moment of a month is the new month" \
  "| 스팟 비용 (UTC 2026-12) | 0.3321 USD (실행 4개 · 예약값으로 센 것 2개) |"
cost_of "$u" --until 2026-11-30T12:00:00Z
has_line "spot cost: a moment inside November" \
  "| 스팟 비용 (UTC 2026-11) | 0.0700 USD (실행 1개 · 예약값으로 센 것 0개) |"
mkdir -p "$tmp/usage-none"
cost_of "$tmp/usage-none"
has_line "spot cost: no file for the month" "| 스팟 비용 (UTC 2026-12) | 0.0000 USD (실행 0개 · 예약값으로 센 것 0개) |"
# Each of these has one good run and one malformed line.
for bad in columns state newline; do
  mkdir -p "$tmp/usage-$bad"
  f="$tmp/usage-$bad/202612.tsv"
  use "$f" a 0.1500 0.0321 완료
  case $bad in
    columns) printf 'v1\t%s\n' "$(printf '%032d' 0)" >> "$f" ;;
    state) use "$f" b 0.1500 - 모름 ;;
    newline) use "$tmp/whole.tsv" b 0.1500 - 예약; printf '%s' "$(cat "$tmp/whole.tsv")" >> "$f" ;;
  esac
  cost_of "$tmp/usage-$bad"
  check "spot cost, malformed $bad: exit code 0" "$?" "0"
  has_line "spot cost, malformed $bad: no sum" "| 스팟 비용 (UTC 2026-12) | 읽지 못함 (맞지 않는 줄 1개) |"
done

# ---- spot stamps ---------------------------------------------------------------
# stamp <name> <line>...
st="$tmp/stamps"
mkdir -p "$st"
stamp() { local name=$1; shift; printf '%s\n' v=2 "$@" > "$st/$name"; }
hash_of() { printf '%0*d' "$2" 0 | tr 0 "$1"; }
# Counted: the period's first second and its last, one under a 64-digit name.
stamp "$(hash_of 1 40)" at=2026-11-30T00:00:00Z 장소=스팟
stamp "$(hash_of 2 64)" at=2026-12-01T23:59:59Z 장소=스팟
# Not counted: the period's end, the second before it, a Mac stamp, one without a
# place, a temporary file.
stamp "$(hash_of 3 40)" at=2026-12-02T00:00:00Z 장소=스팟
stamp "$(hash_of 4 40)" at=2026-11-29T23:59:59Z 장소=스팟
stamp "$(hash_of 5 40)" at=2026-12-01T00:00:00Z 장소=맥
stamp "$(hash_of 6 40)" at=2026-12-01T00:00:00Z
stamp .stamp.abc at=2026-12-01T00:00:00Z 장소=스팟
# Counted apart: no time, and a date that does not exist.
stamp "$(hash_of 7 40)" 장소=스팟
stamp "$(hash_of 8 40)" at=2026-13-40T00:00:00Z 장소=스팟
run_measure --stamp-dir "$st" > "$tmp/out.md" 2> "$tmp/err.txt"
check "spot stamps: exit code 0" "$?" "0"
has_line "spot stamps of the period" "| 기간 안 스팟 도장 수 | 2 |"
has_line "spot stamps without a readable time" "- 도장은 지금 남아 있는 것만 셈 · 시각을 읽지 못한 스팟 도장 2개"

# ---- runs kept on the Mac by the monthly cap -------------------------------------
# Counted: 600 and 10 seconds of ours, 601 of another repository -> 2 of 3 in time,
# median 600, p90 = 3rd of 3 = 601; ours 2 of 2, median 305, p90 = 2nd of 2 = 600.
mkdir -p "$tmp/cap/starts"
CAP="$tmp/cap/starts/202611.tsv"
rec "$CAP" 시작 "$S" 600 0 무인 "$OURS" 맥 맥-스팟불가:상한
rec "$CAP" 시작 $((S + 1)) 601 0 무인 Acme/app 맥 맥-스팟불가:상한
rec "$CAP" 시작 $((S + 2)) 10 0 무인 "$OURS" 맥 맥-복귀:상한
# Not counted: the cap on running instances, another reason, a CI job, a 포기.
rec "$CAP" 시작 $((S + 3)) 5 0 무인 "$OURS" 맥 맥-스팟불가:동시상한
rec "$CAP" 시작 $((S + 4)) 5 0 무인 "$OURS" 맥 맥-한가
rec "$CAP" 시작 $((S + 5)) 5 0 ci "$OURS" 맥 맥-스팟불가:상한
rec "$CAP" 포기 $((S + 6)) 700
heavy_of cap
has_line "monthly cap, whole" "| 전체 | 3 | 67% (2/3) | 10분 0초 / 10분 1초 |"
has_line "monthly cap, ours" "| $OURS | 2 | 100% (2/2) | 5분 5초 / 10분 0초 |"

# ---- unregistered runs and runs outside a repository ------------------------------
# Heavy starts: 3 unregistered (one of another repository), 1 outside a repository,
# 1 with a settings error, 3 others -> 3 of 8 = 37.5% -> 38%.
mkdir -p "$tmp/unreg/starts"
UNREG="$tmp/unreg/starts/202611.tsv"
rec "$UNREG" 시작 "$S" 5 0 무인 "$OURS" 맥 맥-남김:미등록
rec "$UNREG" 시작 $((S + 1)) 5 0 무인 "$OURS" 맥 맥-남김:미등록
rec "$UNREG" 시작 $((S + 2)) 5 0 무인 Acme/app 맥 맥-남김:미등록
rec "$UNREG" 시작 $((S + 3)) 5 0 무인 - 맥 맥-남김:레포밖
rec "$UNREG" 시작 $((S + 4)) 5 0 무인 "$OURS" 맥 맥-남김:설정오류
rec "$UNREG" 시작 $((S + 5)) 5 0 무인 "$OURS" 맥 맥-한가
rec "$UNREG" 시작 $((S + 6)) 5 0 무인 "$OURS" 스팟 스팟-넘침
rec "$UNREG" 시작 $((S + 7)) 5 0 무인 "$OURS" 맥 맥-macos
# In neither number: a CI job, a light run and a 포기.
rec "$UNREG" 시작 $((S + 8)) 5 0 ci "$OURS" 맥 맥-남김:미등록
rec "$UNREG" 시작 $((S + 9)) 5 1 무인 "$OURS" 맥 맥-남김:미등록
rec "$UNREG" 포기 $((S + 10)) 700 0 무인 "$OURS" - 맥-남김:미등록
heavy_of unreg
has_line "reason, 미등록" "| 전체 | 사유 | 맥-남김:미등록 | 3 |"
has_line "reason, 레포밖 by itself" "| 전체 | 사유 | 맥-남김:레포밖 | 1 |"
has_line "reason, 설정오류 by itself" "| 전체 | 사유 | 맥-남김:설정오류 | 1 |"
has_line "the ratio of unregistered runs" "미등록 비율: 3/8 (38%)"

# ---- usage errors --------------------------------------------------------------
for name in --spot-usage-dir --stamp-dir; do
  run_measure "$name" "$tmp/absent" > "$tmp/out.md" 2> "$tmp/err.txt"
  check "an absent $name is a usage error" "$?" "2"
  check "an absent $name prints no report" "$(cat "$tmp/out.md")" ""
done
python3 "$measure" --since 2026-11-30T00:00:00Z > /dev/null 2>&1
check "missing --queue-dir is a usage error" "$?" "2"
python3 "$measure" --queue-dir "$q" > /dev/null 2>&1
check "missing --since is a usage error" "$?" "2"
python3 "$measure" --queue-dir "$tmp/absent" --since 2026-11-30T00:00:00Z > "$tmp/out.md" 2> "$tmp/err.txt"
check "an absent --queue-dir is a usage error" "$?" "2"
check "an absent --queue-dir prints no report" "$(cat "$tmp/out.md")" ""
run_measure --since yesterday > /dev/null 2>&1
check "a time that is not ISO 8601 is a usage error" "$?" "2"
run_measure --since 2026-13-40T00:00:00Z > /dev/null 2>&1
check "a date that does not exist is a usage error" "$?" "2"
run_measure --since 2026-12-02T00:00:00Z > /dev/null 2>&1
check "--since at --until is a usage error" "$?" "2"

echo "test-measure-host-queue: $passed passed, $failures failed"
[ "$failures" -eq 0 ]
