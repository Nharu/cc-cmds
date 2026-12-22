#!/usr/bin/env bash
# test-fleet-close.sh — `fleet-close.sh`, one cycle of the fleet's closing job.
#
# WHAT IS ASSERTED: which runs a cycle takes, what it hands to the run's own
# gate copy, what it makes of the exit status, and which rows it writes. The
# census and the judgements are the real ones. The gate copy is a stand-in that
# records its call, except in two places: the run whose copy is this tree's own
# plugin, which the real gate closes, and — when FLEET_CLOSE_OLD_COPY names a
# plugin directory of an older release — the run whose copy does not know the
# fleet's argument.
#
# Compatibility: bash 3.2.

set -uo pipefail

CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD
export CC_CMDS_SESSION_NOTIFY=0
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
# shellcheck source=run-fixture.sh
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-fleet-close.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
trap 'fx_reap; rm -rf "$WORK"' EXIT

# ONE CASE CLOSES A RUN THROUGH THE REAL GATE, and an ending run reaches past the
# fixture: it starts a detached attention round that calls a model, opening the
# run looks its credentials up in the login keychain, and the metrics and
# halt-report rounds can file to a tracker. A suite that leaves one of these on
# still passes, so all of them are off for the whole process, before the first
# call. `claude` is a stand-in that writes its call down, and the case asserts
# that no round started and nobody called it. `CI` is cleared because it turns
# the round off by itself, which would let the assertion pass without the switch.
#
# THE KEYCHAIN HAS NO SUCH ASSERTION: the gate puts the system directories ahead
# of PATH, so on macOS a stand-in `security` is never the one that runs. The two
# tokens keep the gate from asking, and the service name is one no keychain
# holds, so a lookup that did happen would find nothing.
CC_CMDS_ATTENTION=off
export CC_CMDS_ATTENTION
unset CI
export CC_GATE_TOKEN_RO=fleet-close-ro-fixture CC_GATE_TOKEN_RW=fleet-close-rw-fixture
export CC_GATE_KEYCHAIN=fleet-close-no-such-service
export GH_CONFIG_DIR="$WORK/gh-offline" GH_HOST=invalid.invalid GH_TOKEN='' GITHUB_TOKEN='' \
  GH_ENTERPRISE_TOKEN='' GITHUB_ENTERPRISE_TOKEN='' GH_NO_UPDATE_NOTIFIER=1
export XDG_CONFIG_HOME="$WORK/config" CC_GATE_PIN_SYNC_DISABLE=1
unset CLAUDE_CODE_SESSION_ID
export TEST_OUTSIDE_CALLS="$WORK/outside-calls"
: > "$TEST_OUTSIDE_CALLS"
mkdir -p "$WORK/gh-offline" "$WORK/config" "$WORK/bin"
cat > "$WORK/bin/claude" <<'STUB'
#!/bin/sh
case " $* " in *' -p '*) printf 'claude -p\n' >> "$TEST_OUTSIDE_CALLS"; exit 1 ;; esac
exit 0
STUB
printf '#!/bin/sh\nprintf "%%s\\n" \x27{"fired":[],"close":[]}\x27\n' > "$WORK/bin/metrics-noop"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/halt-stops-noop"
chmod 755 "$WORK/bin/claude" "$WORK/bin/metrics-noop" "$WORK/bin/halt-stops-noop"
export PATH="$WORK/bin:$PATH" CC_CLAUDE_BIN="$WORK/bin/claude"
export CC_METRICS_COLLECTOR="$WORK/bin/metrics-noop" CC_METRICS_FILING_FILE="$WORK/no-such-metrics-filing"
export CC_HALT_STOPS="$WORK/bin/halt-stops-noop" CC_HALT_BACKLOG=
# Opening a run copies the tagged rules of the developer's own CLAUDE.md, so the
# source is a fixture with no tag.
printf -- '- an untagged fixture rule\n' > "$WORK/personal-untagged.md"
export CC_GATE_PERSONAL_RULES_SOURCE="$WORK/personal-untagged.md"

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

NOW=1797100000
TAB=$(printf '\t')
CLOSE_SH="$ORCH/fleet-close.sh"

fresh() {
  # fresh <name> [<armed epoch>] — an empty host: its own run root, documents
  # and pace directory, switched on at <armed epoch> (1 when not given).
  export XDG_STATE_HOME="$WORK/$1/state"
  export FLEET_PACE_ROOT="$WORK/$1/pace"
  ROOT="$XDG_STATE_HOME/cc-cmds/run"
  DOCS="$WORK/$1/docs"
  LOG="$FLEET_PACE_ROOT/close-log.tsv"
  export TEST_CLOSE_CALLS="$WORK/$1/calls"
  mkdir -p "$ROOT" "$DOCS" "$FLEET_PACE_ROOT/busy"
  : > "$TEST_CLOSE_CALLS"
  printf '%s\n' "${2:-1}" > "$FLEET_PACE_ROOT/close-armed-at"
}
cycle() {
  # cycle [<arg>...] — one cycle at NOW from the directory launchd uses; stderr
  # in $WORK/err, status in RC.
  RC=0
  ( cd / && "$BASH" "$CLOSE_SH" --now "$NOW" "$@" ) > "$WORK/out" 2> "$WORK/err" || RC=$?
}
manifest() { printf '## 인가\n**벽시계 마감**: %s\n' "$2" > "$1"; }
stub_gate() {
  # stub_gate <run-dir> <안다|모른다> <exit> [<done text>] — a gate copy that
  # records its call, writes `done` when a text is given, and exits <exit>. The
  # second argument says whether its bytes carry the fleet's argument.
  local dir="$1/plugin/cc-cmds/orchestrator"
  mkdir -p "$dir"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'run=${0%%/plugin/*}\n'
    printf 'printf "%%s|%%s|%%s\\n" "${run##*/}" "$*" "$(compgen -v CC_PIPELINE_ | tr "\\n" " ")" >> "$TEST_CLOSE_CALLS"\n'
    [ "$2" != 안다 ] || printf 'case "" in --by-fleet) ;; esac\n'
    [ -z "${4:-}" ] || printf 'printf "%%s\\n" "%s" > "$run/done"\n' "$4"
    printf 'printf "first\\nlast\\tline %s\\n" >&2\nexit %s\n' "$3" "$3"
  } > "$dir/gate.sh"
  chmod 755 "$dir/gate.sh"
}
mk() {
  # mk <run id> <deadline epoch|deadline text> [<안다|모른다> <exit> [<done text>]] —
  # an abandoned run with a ledger, a manifest beside it and a gate copy, which
  # closes the run when nothing else is asked for.
  local dl="$2"
  fx_mkrun "$1"
  rm -f "$FX_LEDGER"
  FX_LEDGER="$DOCS/$1.md"
  : > "$FX_LEDGER"
  fx_segment S1 구현중
  fx_ledger_path
  case "$dl" in *[!0-9]*|'') ;; *) dl=$(cc_epoch_to_iso "$dl") ;; esac
  manifest "$DOCS/$1.plan.md" "$dl"
  if [ "$#" -ge 4 ]; then stub_gate "$FX_RUN_DIR" "$3" "$4" "${5:-}"
  else stub_gate "$FX_RUN_DIR" 안다 0 '종단 — 대역'; fi
}
rows() { LC_ALL=C awk -F'\t' '!/^#/ { print $3 " " $4 " " $5 }' "$LOG" 2>/dev/null; }
row_count() { rows | grep -c . || true; }
called() { cut -d'|' -f1 "$TEST_CLOSE_CALLS" | tr '\n' ' '; }
run_bytes() { find "$1" -print | LC_ALL=C sort; find "$1" -type f -exec cksum {} + | LC_ALL=C sort; }
OLD=$((NOW - 200000))

# --- 닫음 -------------------------------------------------------------------
fresh closes
mk 20260101-aaaaaaaa "$OLD"
export CC_PIPELINE_RUN_ID=inherited CC_PIPELINE_STAGE_ID=S9#1
cycle
unset CC_PIPELINE_RUN_ID CC_PIPELINE_STAGE_ID
check '닫음: 종료 0' "$RC" 0
check '닫음: 런의 고정 사본을 파이프라인 변수 없이 한 번 부른다' "$(cat "$TEST_CLOSE_CALLS")" \
  "20260101-aaaaaaaa|end-abandoned --manifest $DOCS/20260101-aaaaaaaa.plan.md --cause 포기 --by-fleet|"
check '닫음: 기록의 첫 줄' "$(sed -n 1p "$LOG")" '# cc-fleet-close-log v1'
check '닫음: 기록 한 줄은 여섯 필드이고 상세의 탭은 공백이다' "$(sed -n '2,$p' "$LOG")" \
  "$NOW$TAB$(cc_epoch_to_iso "$NOW")${TAB}20260101-aaaaaaaa${TAB}닫음${TAB}-${TAB}last line 0"
check '닫음: 끝난 주기는 락을 남기지 않는다' "$(ls -A "$FLEET_PACE_ROOT" | tr '\n' ' ')" 'busy close-armed-at close-log.tsv '
cycle
check '닫음: 끝난 런은 다음 주기에 부르지 않는다' "$RC:$(called):$(row_count)" '0:20260101-aaaaaaaa :1'
rm -f "$ROOT/20260101-aaaaaaaa/done"
cycle
check '닫음: 같은 런의 닫음 이 이어져도 다시 쓴다' "$(row_count)" 2

# --- 아는 사본 --------------------------------------------------------------
# The gate judges at the real time, so this run's deadline and this cycle's
# time are real ones.
real_manifest() {
  # real_manifest <run id> <deadline> — a manifest and an authorization the gate
  # accepts, and the path its ledger is read from, in RM_MANIFEST and RM_LEDGER.
  # The binding digest is left out, which the gate warns about and accepts.
  local id="$1" common trow tdig pdig plan='{ "steps": [] }'
  common=$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir)
  trow="- \`target\` | 별칭=main | 메인 워크트리=$REPO | 공통 git 디렉터리=$common | 베이스 브랜치=main | 홈=예 | 원격 슬러그=t/$id | 절단점=커밋 | 말단 행위 상한=없음"
  tdig=$(printf '%s\n' "$trow" | sed 's/[[:space:]]\{1,\}/ /g' | sort | shasum -a 256 | cut -d' ' -f1)
  pdig=$(printf '%s\n' "$plan" | shasum -a 256 | cut -d' ' -f1)
  RM_MANIFEST="$REPO/docs/pipeline-run/$id.plan.md"
  RM_LEDGER="$REPO/docs/pipeline-run/$id.md"
  {
    printf '# 파이프라인 런 매니페스트 — %s\n' "$id"
    printf '<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n' "$id"
    printf '     anchor-kind=repo; anchor-key=t/%s;\n' "$id"
    printf '     owner-doc=(없음); origin-worktree=%s;\n' "$REPO"
    printf '     NOT a design doc; mechanism-local, never staged by a skill -->\n\n'
    printf '## 런 정체\n**킥오프 일시**: 2026-01-01T00:00:00Z\n**런 id**: %s\n' "$id"
    printf '**앵커 종류**: repo\n**앵커 키**: t/%s\n**사용자 확인 문면**: 테스트 픽스처\n\n' "$id"
    printf '## 의도\n```text\n테스트\n```\n\n'
    printf '## 대상\n**대상 맵 다이제스트**: %s\n%s\n\n' "$tdig" "$trow"
    printf '## 요소\n**설계 문서**: (없음)\n**적용 주체**: (해당 없음)\n\n'
    printf '## 실행 계획\n**계획 다이제스트**: %s\n**승인 문면**: 테스트\n```json\n%s\n```\n\n' "$pdig" "$plan"
    printf '## 인가\n**런 최대 절단점**: 커밋\n**종료 지점**: 픽스처가 끝나면\n'
    printf '**벽시계 마감**: %s\n**시각 정합 마커**: 없음\n' "$2"
    printf '**사다리 가용 단 수**: 4\n**미선언 상황 처분**: park\n'
  } > "$RM_MANIFEST"
  {
    printf '# 파이프라인 인가 기록 — %s\n' "$id"
    printf '<!-- cc-pipeline-grant v1; writer=autopilot; reader=orchestrator; owner-doc=(없음); origin-worktree=%s; NOT a design doc; mechanism-local, never staged by a skill -->\n\n' "$REPO"
    printf '## 인가 %s\n**인가 일시**: 2026-01-01T00:00:00Z\n**종료 지점**: 픽스처\n' "$id"
    printf '**권한 절단점**: 커밋\n**말단 행위 상한**: 없음\n**직렬 웨이브 고지**: 해당 없음\n'
    printf '**시각 정합 마커**: 없음\n**사용자 확인 문면**: 픽스처 인가\n'
    printf '**설계 문서 전체 sha256**: (해당 없음)\n**보고서**: %s\n' "$RM_LEDGER"
  } > "$REPO/docs/pipeline-grant/$id.md"
}
fresh known
REPO="$WORK/known/repo"
mkdir -p "$REPO/docs/pipeline-run" "$REPO/docs/pipeline-grant"
( cd "$REPO" && git init -q . && git config user.email t@example.invalid && git config user.name T \
  && echo one > a.txt && git add -A && git commit -q --no-gpg-sign -m one && git branch -M main ) >/dev/null 2>&1
real_now=$(date -u +%s)
fx_mkrun 20260101-abcdef01
rm -f "$FX_LEDGER"
real_manifest 20260101-abcdef01 "$(cc_epoch_to_iso "$((real_now - 90100))")"
FX_LEDGER="$RM_LEDGER"
: > "$FX_LEDGER"
fx_segment S1 구현중
fx_ledger_path
printf 'manifest=%s\n' "$RM_MANIFEST" > "$FX_RUN_DIR/seat-call"
mkdir -p "$FX_RUN_DIR/plugin"
cp -R "$repo_root/plugins/cc-cmds" "$FX_RUN_DIR/plugin/cc-cmds"
cycle --now "$real_now"
check '아는 사본: 진짜 게이트가 런을 닫는다' \
  "$RC:$(rows):$( [ -s "$FX_RUN_DIR/done" ] && printf done)" '0:20260101-abcdef01 닫음 -:done'
[ "$(rows)" = '20260101-abcdef01 닫음 -' ] || sed 's/^/    /' "$WORK/err" "$LOG"
check '아는 사본: 종료 행 하나가 함대의 닫음을 적는다' \
  "$(grep -F '| 결정=종료 |' "$RM_LEDGER" | grep -F '종료 부류=포기' | grep -c '근거=함대가 닫음' || true)" 1
# The ending takes the round's lock before it returns, and a round that let go
# has moved the record on, so an open record alone in the directory means that
# no round was started — not that it has not called yet.
ATTN="$XDG_STATE_HOME/cc-cmds/attention-round"
check '아는 사본: 닫음이 주의 좌석 회차를 띄우지 않는다' \
  "$( (cd "$ATTN" && find . -type f | LC_ALL=C sort | tr '\n' ' ') ):$(jq -r '.["상태"]' "$ATTN/runs/20260101-abcdef01.json")" \
  './runs/20260101-abcdef01.json :열림'
check '아는 사본: 모델을 부르지 않는다' "$(cat "$TEST_OUTSIDE_CALLS")" ''

# --- 모르는 사본 ------------------------------------------------------------
fresh unknown
mk 20260101-00000001 "$OLD" 모른다 2
if [ -n "${FLEET_CLOSE_OLD_COPY:-}" ]; then
  printf '모르는 사본: 실제 옛 사본으로 돈다 — %s\n' "$FLEET_CLOSE_OLD_COPY"
  rm -rf "$FX_RUN_DIR/plugin/cc-cmds"
  cp -R "$FLEET_CLOSE_OLD_COPY" "$FX_RUN_DIR/plugin/cc-cmds"
else
  printf '모르는 사본: 모르는 인자에 2 로 끝나는 대역으로 돈다\n'
fi
before=$(run_bytes "$FX_RUN_DIR")
ledger_before=$(cksum < "$FX_LEDGER")
cycle
check '모르는 사본: 2 로 끝난 게이트를 함대호출모름 한 줄로 기록한다' "$RC:$(rows)" \
  '0:20260101-00000001 닫지않음 함대호출모름'
check '모르는 사본: 런 디렉터리가 바이트 그대로다' "$(run_bytes "$FX_RUN_DIR")" "$before"
check '모르는 사본: 원장이 바이트 그대로다' "$(cksum < "$FX_LEDGER")" "$ledger_before"
cycle
check '모르는 사본: 두 번째 주기에 줄 수가 그대로다' "$RC:$(row_count)" 0:1

# --- 원장 없는 런 -----------------------------------------------------------
fresh noledger
mk 20260101-00000002 "$OLD"
rm -f "$FX_LEDGER" "$FX_RUN_DIR/ledger-path"
printf 'manifest=%s\n' "$DOCS/20260101-00000002.plan.md" > "$FX_RUN_DIR/seat-call"
cycle
check '원장 없는 런: 게이트를 부르지 않는다' "$RC:$(called)" 0:
check '원장 없는 런: 기록 한 줄' "$(rows)" '20260101-00000002 닫지않음 원장없음'
cycle
check '원장 없는 런: 두 번째 주기에 줄 수가 그대로다' "$(called):$(row_count)" :1

# --- 게이트의 종료 코드 -----------------------------------------------------
# Each run has a host of its own, so the row read back is that run's.
outcome() {
  # outcome <name> <want> <안다|모른다> <exit> [<done text>]
  fresh "outcome-$pass-$fail"
  mk 20260101-00000003 "$OLD" "$3" "$4" "${5:-}"
  cycle
  check "$1" "$RC:$(rows)" "0:20260101-00000003 $2"
}
outcome '종료 코드 0 인데 done 이 없으면 실패다' '실패 done없음' 안다 0
outcome '인자를 아는 사본의 종료 코드 2 는 호출 오류다' '실패 호출오류' 안다 2
outcome '종료 코드 3 은 게이트의 거절이다' '닫지않음 게이트거절' 안다 3
outcome '그 밖의 종료 코드는 숫자를 적는다' '실패 게이트종료7' 안다 7
fresh nocopy
mk 20260101-00000004 "$OLD"; rm -rf "$FX_RUN_DIR/plugin"
mk 20260101-00000005 "$OLD"; chmod 644 "$FX_RUN_DIR/plugin/cc-cmds/orchestrator/gate.sh"
cycle
check '고정 사본이 없거나 실행 파일이 아니면 부르지 않고 기록한다' "$(called):$(rows)" \
  ':20260101-00000004 닫지않음 고정사본없음
20260101-00000005 닫지않음 고정사본없음'

# --- 판독불가의 까닭 --------------------------------------------------------
fresh unreadable
mk 20260101-000000a1 "$OLD"; rm -f "$DOCS/20260101-000000a1.plan.md"
mk 20260101-000000a2 없음
mk 20260101-000000a3 '(없음)'
mk 20260101-000000a4 "$OLD"; printf '## 인가\n' > "$DOCS/20260101-000000a4.plan.md"
mk 20260101-000000a5 '내일 아침'
mk 20260101-000000a6 "$OLD"; printf 'broken\n' > "$FX_RUN_DIR/launch"
cycle
check '판독불가: 까닭을 매니페스트와 마감 값으로 가른다' "$(called):$(rows)" \
  ':20260101-000000a1 닫지않음 매니페스트없음
20260101-000000a2 닫지않음 마감없음
20260101-000000a3 닫지않음 마감없음
20260101-000000a4 닫지않음 마감없음
20260101-000000a5 닫지않음 마감판독불가
20260101-000000a6 닫지않음 마감판독불가'
cycle
check '바뀔 때만: 같은 까닭이면 다시 쓰지 않는다' "$(row_count)" 6
manifest "$DOCS/20260101-000000a2.plan.md" '모레'
cycle
manifest "$DOCS/20260101-000000a2.plan.md" 없음
cycle
check '바뀔 때만: 까닭이 바뀌면 쓰고, 되돌아와도 쓴다' "$(rows | sed -n '7,$p')" \
  '20260101-000000a2 닫지않음 마감판독불가
20260101-000000a2 닫지않음 마감없음'

# --- 정상 상태는 기록하지 않는다 --------------------------------------------
fresh quiet
mk 20260101-000000b1 "$((NOW + 100))"
mk 20260101-000000b2 "$OLD"; fx_approval a1 대기
mk 20260101-000000b3 "$OLD"; fx_stage_live S1
mk 20260101-000000b4 "$OLD"; fx_done
mk 20260101-000000b5 "$((NOW - 86400))"
cycle
check '마감 전·승인 대기·살아 있음·종단·24시간 이하는 부르지도 기록하지도 않는다' \
  "$RC:$(called):$( [ -e "$LOG" ] && printf log)" '0::'
NOW=$((NOW + 1))
cycle
check '24시간을 1초 넘기면 닫는다' "$(called):$(rows)" '20260101-000000b5 :20260101-000000b5 닫음 -'
NOW=$((NOW - 1))

# --- 켜지기 전 마감 ---------------------------------------------------------
fresh armed "$((NOW - 100000))"
mk 20260101-000000c1 "$((NOW - 100001))"
mk 20260101-000000c2 "$((NOW - 100000))"
cycle
check '켜지기 전에 지난 마감은 닫지 않고, 켜진 시각과 같은 마감은 닫는다' "$(called):$(rows)" \
  '20260101-000000c2 :20260101-000000c1 닫지않음 켜지기전마감
20260101-000000c2 닫음 -'
cycle
check '켜지기 전 마감은 한 번만 기록한다' "$(row_count)" 2

# --- 활성화 시각 ------------------------------------------------------------
fresh arming
rm -f "$FLEET_PACE_ROOT/close-armed-at"
mk 20260101-000000d1 "$OLD"
cycle
check '첫 주기는 활성화 시각을 적고 그 전 마감을 닫지 않는다' \
  "$(cat "$FLEET_PACE_ROOT/close-armed-at"):$(called):$(rows)" "$NOW::20260101-000000d1 닫지않음 켜지기전마감"
NOW=$((NOW + 3600)); cycle; NOW=$((NOW - 3600))
check '다음 주기는 활성화 시각을 바꾸지 않는다' \
  "$(cat "$FLEET_PACE_ROOT/close-armed-at"):$(ls -A "$FLEET_PACE_ROOT" | grep -c '^\.' || true)" "$NOW:0"
for junk in '' 'soon' "1${TAB}2" $'1\n2' 12345678901234567890; do
  fresh "junk-$pass-$fail"
  mk 20260101-000000d2 "$OLD"
  mk 20260101-000000d3 없음
  printf '%s' "$junk" > "$FLEET_PACE_ROOT/close-armed-at"
  cycle
  check "활성화 시각이 숫자 한 줄이 아니면($(printf '%q' "$junk")) 닫지 않고 판독불가만 적는다" \
    "$RC:$(called):$(rows):$(grep -c 'close-armed-at' "$WORK/err" || true):$(cat "$FLEET_PACE_ROOT/close-armed-at")" \
    "0::20260101-000000d3 닫지않음 마감없음:1:$junk"
done

# --- 주기 상한과 순서 -------------------------------------------------------
fresh cap
mk 20260101-000000e1 "$((OLD + 50))"
mk 20260101-000000e2 "$((OLD + 10))"
mk 20260101-000000e4 "$((OLD + 20))"
mk 20260101-000000e3 "$((OLD + 20))"
mk 20260101-000000e5 "$((OLD + 90))"
cycle
check '한 주기는 마감이 이른 순, 같으면 런 id 순으로 셋을 닫는다' "$(called):$(row_count)" \
  '20260101-000000e2 20260101-000000e3 20260101-000000e4 :3'
: > "$TEST_CLOSE_CALLS"
cycle
check '다음 주기가 남은 런을 닫는다' "$(called):$(row_count)" '20260101-000000e1 20260101-000000e5 :5'

# Five runs that stay open, one per way of staying open, all with older
# deadlines than the runs that can close.
fresh cap-open
mk 20260101-00000e01 "$OLD"; rm -rf "$FX_RUN_DIR/plugin"
mk 20260101-00000e02 "$((OLD + 1))" 모른다 2
mk 20260101-00000e03 "$((OLD + 2))" 안다 3
mk 20260101-00000e04 "$((OLD + 3))" 안다 7
mk 20260101-00000e05 "$((OLD + 4))" 안다 0
mk 20260101-00000e06 "$((OLD + 5))"
mk 20260101-00000e07 "$((OLD + 6))"
mk 20260101-00000e08 "$((OLD + 7))"
mk 20260101-00000e09 "$((OLD + 8))"
cycle
check '닫을 수 없는 런은 상한을 쓰지 않아 그 뒤의 셋이 닫힌다' "$(rows)" \
  '20260101-00000e01 닫지않음 고정사본없음
20260101-00000e02 닫지않음 함대호출모름
20260101-00000e03 닫지않음 게이트거절
20260101-00000e04 실패 게이트종료7
20260101-00000e05 실패 done없음
20260101-00000e06 닫음 -
20260101-00000e07 닫음 -
20260101-00000e08 닫음 -'
cycle
check '닫을 수 없는 런이 남아 있어도 다음 주기가 남은 런을 닫는다' "$(rows | sed -n '9,$p')" \
  '20260101-00000e09 닫음 -'
fresh cap-done
mk 20260101-00000e11 "$OLD" 안다 7 '종단 — 대역'
mk 20260101-00000e12 "$((OLD + 1))"
mk 20260101-00000e13 "$((OLD + 2))"
mk 20260101-00000e14 "$((OLD + 3))"
cycle
check '게이트가 실패로 끝났어도 done 을 쓴 런은 상한에 든다' "$(called)" \
  '20260101-00000e11 20260101-00000e12 20260101-00000e13 '

# --- 끄기 파일 --------------------------------------------------------------
fresh off
rm -f "$FLEET_PACE_ROOT/close-armed-at"
mk 20260101-000000f1 "$OLD"
: > "$FLEET_PACE_ROOT/close.off"
cycle
check '빈 close.off 도 작업을 끈다' "$RC:$(called):$(ls -A "$FLEET_PACE_ROOT" | tr '\n' ' '):$(grep -c 'close.off' "$WORK/err" || true)" \
  '0::busy close.off :1'
RC=0
( cd / && "$BASH" "$ORCH/fleet.sh" close ) > /dev/null 2> "$WORK/err" || RC=$?
check 'fleet.sh close 가 같은 pace 폴더로 이 작업을 부른다' "$RC:$(grep -c 'fleet-close.*close.off' "$WORK/err" || true)" 0:1

# --- 락 ---------------------------------------------------------------------
fresh lock
mk 20260101-000000f2 "$OLD"
mkdir "$FLEET_PACE_ROOT/close.lock"
cycle
check '락: pid 가 아직 없는 락은 산 것으로 본다' "$RC:$(called):$( [ -d "$FLEET_PACE_ROOT/close.lock" ] && printf held)" '0::held'
printf '%s\n' "$$" > "$FLEET_PACE_ROOT/close.lock/pid"
cycle
check '락: 산 pid 의 락이면 물러나고 그 락을 남긴다' \
  "$RC:$(called):$(cat "$FLEET_PACE_ROOT/close.lock/pid"):$(grep -c "pid $$" "$WORK/err" || true)" "0::$$:1"
printf '99999999\n' > "$FLEET_PACE_ROOT/close.lock/pid"
cycle
check '락: 죽은 pid 의 락은 걷고 이 주기를 돈다' \
  "$RC:$(called):$( [ -e "$FLEET_PACE_ROOT/close.lock" ] && printf held)" '0:20260101-000000f2 :'

# --- 인구 조사 --------------------------------------------------------------
# A copy of the job beside a stand-in census, for what the real one never says.
ALT="$WORK/alt"
mkdir -p "$ALT"
cp "$CLOSE_SH" "$ORCH/liveness.sh" "$ALT/"
census_says() {
  # census_says <exit> <text> — the stand-in prints <text> and exits <exit>.
  printf '%s\n' "$2" > "$ALT/say"
  printf '#!/usr/bin/env bash\ncat "%s"\nexit %s\n' "$ALT/say" "$1" > "$ALT/fleet-census.sh"
  chmod 755 "$ALT/fleet-census.sh"
}
CLOSE_SH="$ALT/fleet-close.sh"
fresh census
mk 20260101-000000f3 "$OLD"
row() { printf '%s\t죽음\t-\t-\t%s\t%s\t%s\t%s\t%s' "$1" "$2" "$3" "$DOCS/$1.md" "$DOCS/$1.plan.md" "$ROOT/$1"; }
census_says 1 "cc-fleet-census v1$TAB$NOW
$(row 20260101-000000f3 "$OLD" 닫음)"
cycle
check '인구 조사가 실패하면 1 이고 아무것도 닫지 않는다' "$RC:$(called):$(rows)" 1::
census_says 0 "cc-fleet-census v2$TAB$NOW
$(row 20260101-000000f3 "$OLD" 닫음)"
cycle
check '모르는 버전의 머리 줄이면 1 이고 아무것도 닫지 않는다' "$RC:$(called):$(rows)" 1::
fx_approval a1 대기
census_says 0 "cc-fleet-census v1$TAB$NOW
$(row 20260101-000000f3 "$OLD" 닫음)"
cycle
check '인구 조사 뒤에 판정이 바뀐 런은 부르지도 기록하지도 않는다' "$RC:$(called):$(rows)" 0::
census_says 0 "cc-fleet-census v1$TAB$NOW
$(row 20260101-000000f3 "$OLD" 판독불가)"
cycle
check '나머지 판독불가는 생존불명 이다' "$RC:$(called):$(rows)" '0::20260101-000000f3 닫지않음 생존불명'
CLOSE_SH="$ORCH/fleet-close.sh"
fresh noroot
cycle --run-root "$WORK/none"
check '읽을 수 없는 run root 는 1 이다' "$RC:$( [ -e "$FLEET_PACE_ROOT/close.lock" ] && printf held)" 1:

# --- 인자 -------------------------------------------------------------------
refuses() {
  # refuses <name> <arg>...
  local name="$1"; shift
  RC=0
  "$BASH" "$CLOSE_SH" "$@" > "$WORK/out" 2> "$WORK/err" || RC=$?
  check "$name" "$RC:$(grep -c '^usage: ' "$WORK/err" || true)" 2:1
}
refuses '모르는 인자' --all
refuses '값이 없는 --run-root' --run-root
refuses '빈 --pace-root' --pace-root ''
refuses '값이 없는 --now' --now
refuses '정수가 아닌 --now' --now 1x
fresh flags
mk 20260101-000000f4 "$OLD"
mkdir -p "$WORK/other"
printf '1\n' > "$WORK/other/close-armed-at"
cycle --run-root "$ROOT" --pace-root "$WORK/other"
check '--pace-root 가 환경의 pace 폴더보다 앞선다' \
  "$(called):$( [ -e "$LOG" ] && printf env)$( [ -e "$WORK/other/close-log.tsv" ] && printf arg)" '20260101-000000f4 :arg'

printf '\n%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
