#!/usr/bin/env bash
# test-fleet-census.sh — `fleet-census.sh`, the list of every open run on a host.
#
# TWO THINGS ARE ASSERTED: which directories become a row, and that a row says
# what the functions of `liveness.sh` say. The judgements themselves belong to
# `test-run-liveness.sh`; here each row is compared with the three functions
# called one by one at the same time.
#
# Compatibility: bash 3.2.

set -uo pipefail

export CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_DASHBOARD=off
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
# shellcheck source=run-fixture.sh
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-fleet-census.XXXXXX")
WORK=$(cd "$WORK" && pwd)
TREE="$WORK/tree"
export XDG_STATE_HOME="$TREE/state"
export FLEET_PACE_ROOT="$TREE/pace"
export CC_SYSCTL_TEST_VALUES="kern.waketime=1797000000"
trap 'fx_reap; chmod 700 "$WORK/locked" 2>/dev/null; rm -rf "$WORK"' EXIT

# shellcheck source=../plugins/cc-cmds/orchestrator/liveness.sh
. "$ORCH/liveness.sh"

pass=0
fail=0
ok()  { pass=$((pass + 1)); printf 'PASS: %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL: %s\n' "$1"; [ -z "${2:-}" ] || printf '    %s\n' "$2"; }
check() {
  # check <name> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "기대 '$3', 관측 '$2'"; fi
}
tree_list() { find "$TREE" -print | LC_ALL=C sort; find "$TREE" -type f -exec cksum {} + | LC_ALL=C sort; }
census() {
  # census <arg>... — stdout in $WORK/out, stderr in $WORK/err, status in RC.
  RC=0
  "$BASH" "$ORCH/fleet-census.sh" "$@" > "$WORK/out" 2> "$WORK/err" || RC=$?
}
field() {
  # field <run id> <n> — the n-th field of that run's row.
  LC_ALL=C awk -F'\t' -v id="$1" -v n="$2" 'NR > 1 && $1 == id { print $n }' "$WORK/out"
}

ROOT="$XDG_STATE_HOME/cc-cmds/run"
DOCS="$TREE/docs"
mkdir -p "$ROOT" "$DOCS" "$FLEET_PACE_ROOT/busy"
NOW=1797100000
# The deadline of one run lies between these two times.
NOW_PAST=1797200000
TAB=$(printf '\t')

manifest() { printf '## 인가\n**벽시계 마감**: %s\n' "$2" > "$1"; }
run_with_ledger() {
  # run_with_ledger <id> — a run whose ledger sits in the documents directory and
  # is named by `ledger-path`, with one unfinished segment.
  fx_mkrun "$1"
  rm -f "$FX_LEDGER"
  FX_LEDGER="$DOCS/$1.md"
  : > "$FX_LEDGER"
  fx_segment S1 구현중
  fx_ledger_path
}

# `seat-call` names the manifest; its last line of that key is the one read.
run_with_ledger 20260101-aaaaaaaa
manifest "$DOCS/elsewhere.plan.md" 2020-01-01T00:00:00Z
printf 'schema=1\nmanifest=%s\nmanifest=%s\n' "$DOCS/older.plan.md" "$DOCS/elsewhere.plan.md" > "$FX_RUN_DIR/seat-call"
# The manifest beside the ledger, because `seat-call` names a file that is gone.
run_with_ledger 20260101-bbbbbbbb
manifest "$DOCS/20260101-bbbbbbbb.plan.md" 2099-01-01T00:00:00Z
printf 'manifest=%s\n' "$DOCS/gone.plan.md" > "$FX_RUN_DIR/seat-call"
fx_stage_live S1
# No `seat-call`, and a manifest beside the ledger.
run_with_ledger 20260101-cccccccc
manifest "$DOCS/20260101-cccccccc.plan.md" 2020-01-01T00:00:00Z
fx_approval a1 대기
# No manifest at all.
run_with_ledger 20260101-dddddddd
# An empty `done` ends nothing.
run_with_ledger 20260101-eeeeeeee
manifest "$DOCS/20260101-eeeeeeee.plan.md" 2020-01-01T00:00:00Z
: > "$FX_RUN_DIR/done"
# A finished run with a ledger that could be read.
run_with_ledger 20260101-ffffffff
manifest "$DOCS/20260101-ffffffff.plan.md" 2020-01-01T00:00:00Z
fx_done
# `ledger-path` names another run's ledger.
fx_mkrun 20260102-aaaaaaaa; printf '%s\n' "$DOCS/20260101-aaaaaaaa.md" > "$FX_RUN_DIR/ledger-path"
# `ledger-path` names a file that is gone.
fx_mkrun 20260102-bbbbbbbb; printf '%s\n' "$DOCS/20260102-bbbbbbbb.md" > "$FX_RUN_DIR/ledger-path"
# A manifest that is read and whose deadline is not a time.
run_with_ledger 20260103-aaaaaaaa
manifest "$DOCS/20260103-aaaaaaaa.plan.md" '내일 아침'
# A manifest that says there is no deadline.
run_with_ledger 20260103-bbbbbbbb
manifest "$DOCS/20260103-bbbbbbbb.plan.md" 없음
# A dead run whose deadline, epoch 1797120000, is after NOW and before NOW_PAST.
run_with_ledger 20260103-cccccccc
manifest "$DOCS/20260103-cccccccc.plan.md" 2026-12-13T00:00:00Z
# Names that are not run ids, in an order a locale would change.
mkdir "$ROOT/.hidden" "$ROOT/Zeta" "$ROOT/alpha" "$ROOT/name with space" "$ROOT/가"
mkdir "$TREE/linked"; ln -s "$TREE/linked" "$ROOT/link"
# Entries that are not directories.
printf 'x\n' > "$ROOT/plain-file"; ln -s "$TREE/no-such" "$ROOT/broken-link"

before=$(tree_list)
census --now "$NOW"
check '종료 0' "$RC" 0
check '표준 오류가 비어 있음' "$(cat "$WORK/err")" ''
check '헤더 줄' "$(head -1 "$WORK/out")" "cc-fleet-census v1${TAB}$NOW"
check '실린 런과 바이트 순서' "$(awk -F'\t' 'NR > 1 { print $1 }' "$WORK/out")" '.hidden
20260101-aaaaaaaa
20260101-bbbbbbbb
20260101-cccccccc
20260101-dddddddd
20260101-eeeeeeee
20260102-aaaaaaaa
20260102-bbbbbbbb
20260103-aaaaaaaa
20260103-bbbbbbbb
20260103-cccccccc
Zeta
alpha
link
name with space
가'
check '모든 행이 아홉 필드이고 빈 필드가 없음' \
  "$(LC_ALL=C awk -F'\t' 'NR > 1 { b = (NF != 9); for (i = 1; i <= NF; i++) if ($i == "") b = 1; if (b) print }' "$WORK/out")" ''
check '마지막 줄도 개행으로 끝남' "$(tail -c 1 "$WORK/out" | od -An -tx1 | tr -d ' \n')" 0a
check '실행 전후 픽스처 트리가 같음' "$(tree_list)" "$before"

# --- 원장과 매니페스트 찾기 ------------------------------------------------
check 'ledger-path 의 원장' "$(field 20260101-aaaaaaaa 7)" "$DOCS/20260101-aaaaaaaa.md"
check 'seat-call 의 마지막 manifest=' "$(field 20260101-aaaaaaaa 8)" "$DOCS/elsewhere.plan.md"
check 'seat-call 이 없는 파일을 가리키면 원장 옆' "$(field 20260101-bbbbbbbb 8)" "$DOCS/20260101-bbbbbbbb.plan.md"
check 'seat-call 이 없으면 원장 옆' "$(field 20260101-cccccccc 8)" "$DOCS/20260101-cccccccc.plan.md"
check '둘 다 없으면 -' "$(field 20260101-dddddddd 8)" -
check '다른 런의 원장을 가리키는 ledger-path 는 쓰지 않음' "$(field 20260102-aaaaaaaa 7)" -
check '없는 원장을 가리키는 ledger-path 는 쓰지 않음' "$(field 20260102-bbbbbbbb 7)" -
check '아홉째 필드는 런 디렉터리의 절대 경로' "$(field link 9)" "$ROOT/link"

# --- 판정 ------------------------------------------------------------------
check '살아 있는 스테이지' "$(field 20260101-bbbbbbbb 2)" 스테이지
check '닫을 수 있는 런' "$(field 20260101-aaaaaaaa 6)" 닫음
check '빈 done 런은 실리고 판정됨' "$(field 20260101-eeeeeeee 2)" 죽음
check '원장이나 매니페스트가 - 인 행은 닫음이 아님' \
  "$(LC_ALL=C awk -F'\t' 'NR > 1 && ($7 == "-" || $8 == "-") && $6 == "닫음"' "$WORK/out")" ''
check '원장이 없는 런은 불명' "$(field alpha 2)" 불명

# These rows are compared with written-out values: the comparison below calls the
# same functions the census calls, so an error they share would not show there.
judged() {
  # judged <run id> — its liveness, deadline, close verdict and manifest.
  printf '%s %s %s %s' "$(field "$1" 2)" "$(field "$1" 5)" "$(field "$1" 6)" "$(field "$1" 8)"
}
check '매니페스트는 읽히고 마감이 시각이 아닌 런' "$(judged 20260103-aaaaaaaa)" \
  "죽음 - 판독불가 $DOCS/20260103-aaaaaaaa.plan.md"
check '매니페스트는 읽히고 마감이 없음인 런' "$(judged 20260103-bbbbbbbb)" \
  "죽음 - 판독불가 $DOCS/20260103-bbbbbbbb.plan.md"
check '넘긴 now 가 마감 앞이면 마감전' "$(judged 20260103-cccccccc)" \
  "죽음 1797120000 마감전 $DOCS/20260103-cccccccc.plan.md"

arg() { if [ "$1" = - ]; then printf ''; else printf '%s' "$1"; fi; }
rows=0; differ=""
while IFS="$TAB" read -r id v b idle dl close led man dir; do
  [ "$id" != 'cc-fleet-census v1' ] || continue
  rows=$((rows + 1))
  led=$(arg "$led"); man=$(arg "$man")
  want=$(cc_run_liveness "$dir" "$led" "$NOW")
  want="$want$TAB$(cc_run_deadline_epoch "$dir" "$man" || printf -- -)"
  want="$want$TAB$(cc_run_close_verdict "$dir" "$led" "$man" "$NOW")"
  [ "$v$TAB$b$TAB$idle$TAB$dl$TAB$close" = "$want" ] || differ="$differ $id"
done < "$WORK/out"
check '행마다 공개 함수를 따로 부른 값과 같음' "$rows:$differ" 16:

# --- 인자 ------------------------------------------------------------------
cp "$WORK/out" "$WORK/first"
census --now "$NOW" --run-root "$ROOT/"
check '--run-root 에 끝 슬래시가 있어도 같은 출력' "$(cat "$WORK/out")" "$(cat "$WORK/first")"
( cd "$ROOT/.." && "$BASH" "$ORCH/fleet-census.sh" --run-root run --now "$NOW" ) > "$WORK/out" 2>/dev/null
check '상대 경로 --run-root 도 절대 경로로 적음' "$(cat "$WORK/out")" "$(cat "$WORK/first")"
mkdir "$WORK/empty"
census --run-root "$WORK/empty" --now 0012
check '빈 run root 는 헤더 한 줄' "$RC:$(cat "$WORK/out")" "0:cc-fleet-census v1${TAB}12"
census --run-root "$WORK/empty"
case "$(cat "$WORK/out")" in
  "cc-fleet-census v1$TAB"[1-9]*) ok '--now 가 없으면 지금 시각' ;;
  *) bad '--now 가 없으면 지금 시각' "관측 '$(cat "$WORK/out")'" ;;
esac
# A `date` that gives no time: there is no census, whatever it printed.
mkdir "$WORK/baddate"
no_date() {
  # no_date <name> <body of the date stub>
  printf '#!/bin/sh\n%s\n' "$2" > "$WORK/baddate/date"; chmod +x "$WORK/baddate/date"
  PATH="$WORK/baddate:$PATH" census
  check "$1 — 종료 1 이고 표준 출력이 빔" "$RC:$(cat "$WORK/out")" 1:
  check "$1 — 표준 오류 한 줄" "$(grep -c . "$WORK/err")" 1
}
no_date 'date 실패' 'exit 1'
no_date 'date 가 정수가 아닌 값을 냄' 'echo soon'
no_date 'date 가 빈 값을 냄' 'exit 0'
PATH="$WORK/baddate:$PATH" census --now "$NOW"
check '--now 를 넘기면 지금 시각을 읽지 않음' "$RC:$(head -1 "$WORK/out")" "0:cc-fleet-census v1${TAB}$NOW"
refuses() {
  # refuses <name> <want rc> <arg>...
  local name="$1" want="$2"; shift 2
  census "$@"
  check "$name" "$RC:$(cat "$WORK/out")" "$want:"
}
refuses '모르는 인자' 2 --all
refuses '남는 인자' 2 extra
refuses '값이 없는 --run-root' 2 --run-root
refuses '값이 없는 --now' 2 --now
refuses '정수가 아닌 --now' 2 --now 1x
refuses '없는 run root' 1 --run-root "$WORK/none"
refuses '디렉터리가 아닌 run root' 1 --run-root "$ROOT/plain-file"
if [ "$(id -u)" -ne 0 ]; then
  mkdir "$WORK/locked"; chmod 000 "$WORK/locked"
  refuses '읽을 수 없는 run root' 1 --run-root "$WORK/locked"
fi

# --- 정수를 내지 않는 시계 --------------------------------------------------
mkdir "$WORK/stub"
printf '#!/bin/sh\nprintf "now\\n"\n' > "$WORK/stub/date"; chmod +x "$WORK/stub/date"
REAL_PATH=$PATH; PATH="$WORK/stub:$PATH"
refuses '시계가 정수를 내지 않으면 1' 1 --run-root "$WORK/empty"
check '시계 오류는 표준 오류 한 줄' "$(grep -c . "$WORK/err")" 1
census --run-root "$WORK/empty" --now 12
check '--now 를 주면 시계를 보지 않음' "$RC:$(cat "$WORK/out")" "0:cc-fleet-census v1${TAB}12"
PATH=$REAL_PATH

# --- 마감을 지난 now -------------------------------------------------------
census --now "$NOW_PAST"
check '넘긴 now 가 같은 마감을 지나면 닫음' "$(judged 20260103-cccccccc)" \
  "죽음 1797120000 닫음 $DOCS/20260103-cccccccc.plan.md"
check '마감이 시각이 아닌 런은 늦은 now 에서도 판독불가' "$(field 20260103-aaaaaaaa 6)" 판독불가
check '마감이 없음인 런은 늦은 now 에서도 판독불가' "$(field 20260103-bbbbbbbb 6)" 판독불가

# The same dead run a minute on either side of its deadline, so a census that
# dropped `--now` or the deadline's exit code could not pass both.
census --now $((1797120000 - 60))
check '마감 60초 전의 now 는 마감전' "$(field 20260103-cccccccc 6)" 마감전
check '마감 60초 전에도 마감을 읽지 못한 런은 판독불가' "$(field 20260103-aaaaaaaa 6)" 판독불가
census --now $((1797120000 + 60))
check '마감 60초 뒤의 now 는 닫음' "$(field 20260103-cccccccc 6)" 닫음
check '마감 60초 뒤에도 마감을 읽지 못한 런은 판독불가' "$(field 20260103-aaaaaaaa 6)" 판독불가

# --- 행을 깨는 이름 --------------------------------------------------------
mkdir "$WORK/odd" "$WORK/odd/a${TAB}b" "$WORK/odd/plain"
census --run-root "$WORK/odd" --now "$NOW"
check '탭이 든 이름은 싣지 않고 나머지는 실음' "$RC:$(awk -F'\t' 'NR > 1 { print $1 }' "$WORK/out")" 0:plain
check '싣지 않은 이름은 표준 오류 한 줄' "$(grep -c . "$WORK/err")" 1

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
