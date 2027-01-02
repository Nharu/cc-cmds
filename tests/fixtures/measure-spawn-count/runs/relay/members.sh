#!/usr/bin/env bash
# members.sh <gate.sh> <manifest> <member> <turn> <sleep|fifo> — the relay's
# poll while it waits on one member, the gate's own functions run from the start
# of `gate_relay_wait` on. `loop.sh` is the same poll on a live stage's fixture
# alone; this one makes the fixture of the member too.
#
# <member>: stage (a live stage), ci (a segment whose pull request's checks run),
# stage-ci (both), reset (an attempt cut by the usage limit, whose reset is
# ahead), account (a wait for an account with room), base (the base branch's
# reading), recheck (a push check that waits for the load), confirm (a halt
# record whose confirmation command the relay runs), merge (a merge turn another
# live run holds), hold (a push held while the account's jobs are at the budget).
#
# <turn>: quiet, nothing changes between two turns; derive, one ledger row is
# added between two turns, which wakes nothing; sample, every turn of a
# `recheck` wait reads the load; poll, every turn of a `confirm` wait runs the
# command; count, of a `hold` wait every second turn finds the account's job
# count past its time and reads it from the remote, and the turn after that one
# finds a count with a new time.
set -u
engine=$1 manifest=$2 member=$3 turn=$4 pause=$5
run="$XDG_STATE_HOME/cc-cmds/run/R1"
wt="$PWD"
ledger="$wt/docs/pipeline-run/R1.md"
now=$(date -u +%s)
budget="$XDG_STATE_HOME/cc-cmds/ci-budget/t"

live() { # live <prefix> — a process that outlives the measurement, as a stage
  local fp
  mkdir -p "${1%/*}"
  /bin/sleep 900 &
  printf '%s' "$!" > "$1.pid"
  fp=$(LC_ALL=C ps -o lstart= -p "$!")
  # shellcheck disable=SC2086
  set -- "$1" $fp
  fp=$1; shift
  printf '%s\n' "$*" > "$fp.start"
}
sha() { printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1; }
prev=$(sha "$(grep '^- `' "$ledger" | tail -n 1)")
chained() { # chained <row> — ROW is the row with its digest link
  ROW="$1 | prev=$prev"
  prev=$(sha "$ROW")
}
row() { chained "$1"; printf '%s\n' "$ROW" >> "$ledger"; }
handoff() { # handoff <ci> <reset> <base> <confirm> <recheck> <merge>
  row "- \`handoff\` | 교대=1 | 사유=대기 | CI 대기=$1 | 리셋 대기=$2 | master 대기=$3 | 확인 대기=$4 | 재검사 대기=$5 | 머지 차례 대기=$6"
}
parked() { # parked <class> — the settled row of S1's first attempt
  row "- \`stage-result\` | 스테이지=S1 | 세그먼트=S1 | 종류=implement | 파견 id=S1 | 실행 버전=1 | 세션 id=00000000-0000-4000-8000-000000000001 | 종단 부류=$1 | 근거=측정"
}
halt() { # halt <step> <class> <more lines>
  mkdir -p "$run/halt" "$run/log"
  printf '%s\n' '<!-- cc-pipeline-halt v1; 측정 픽스처 -->' "**스킬**: implement-unattended" "**스테이지**: S1#1" \
    "**스텝**: $1" "**분류**: $2" "$3" '<!-- /cc-pipeline-halt v1 -->' > "$run/halt/S1#1.md"
  printf '{"type":"system","subtype":"init"}\n' > "$run/log/S1#1.json"
}
entry() { # entry <run> <segment> <seq> <ready> — one entry of the merge turn
  printf '%s\n' 'cc-merge-turn v1' "run_id=$1" "seg=$2" "run_dir=${run%/*}/$1" "seq=$3" "joined=$now" \
    "ready=$4" dead= expired= driver_pid= driver_fp= > "$turns/q/$1.$2"
}

mkdir -p "$run/log"
case "$member" in stage|stage-ci) live "$run/S1" ;; esac
case "$member" in
  stage) handoff - - - - - - ;;
  ci|stage-ci)
    live "$run/checks"
    handoff S1 - - - - - ;;
  reset)
    printf '%s\n' '{"type":"system","subtype":"init"}' \
      "{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"rejected\",\"resetsAt\":$((now + 86400)),\"rateLimitType\":\"five_hour\"}}" \
      '{"type":"result","subtype":"success","is_error":true,"api_error_status":429}' > "$run/log/S1#1.json"
    parked '한도 종료'
    handoff - S1 - - - - ;;
  account)
    handoff - - - - - -
    row '- `계정 이전` | 결과=대기 | 재개 시각=2099-01-01T00:00:00Z | 근거=측정' ;;
  base)
    mkdir -p "$XDG_STATE_HOME/cc-cmds/pace/master"
    # A red base branch with one signature and one open event, and the ledger's
    # last reading of it the same: the reading is compared whole and wakes
    # nothing. Laid out as the fleet's check writes it.
    tip=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa sig='build / 측정 실패' ev=0123456789ab
    printf '%s\n' '{' '  "schema": "cc-master-state v1",' "  \"observed_at\": \"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"," \
      "  \"observed_at_epoch\": $now," "  \"tip\": \"$tip\"," '  "state": "빨강",' '  "precision": "단언",' \
      '  "signatures": [' "    \"$sig\"" '  ],' '  "failed_runs": [],' '  "events": [' '    {' \
      "      \"id\": \"$ev\"," "      \"first_commit\": \"$tip\"," '      "signatures": [' "        \"$sig\"" '      ],' \
      '      "repair": {' '        "state": "대기"' '      }' '    }' '  ]' '}' \
      > "$XDG_STATE_HOME/cc-cmds/pace/master/t__front__main.json"
    fp=$(printf '%s\n' "$sig" | bash "${engine%/*}/ci-signature.sh" fingerprint)
    row "- \`master 판독\` | 대상=front | 팁=$tip | 상태=빨강 | 정밀도=단언 | 서명 수=1 | 서명 지문=$fp | 사건=$ev:aaaaaaa:-:대기 | 수리 사유=- | 관측=-"
    handoff - - S1 - - - ;;
  recheck)
    halt 'push 전 검사 부하 대기' precondition-failed \
      "**관측 상세**: 이어 갈 일=첫 구현 · 부하=20/8 · 커밋=$(git rev-parse HEAD) · 절=없음 · 목표=없음"
    # The end of the attempt is its stream's last write: now leaves the load
    # unread, ten minutes ago has it read.
    [ "$turn" != sample ] || perl -e 'utime $ARGV[1], $ARGV[1], $ARGV[0] or die' "$run/log/S1#1.json" "$((now - 700))"
    parked '의도된 park'
    handoff - - - - S1 - ;;
  confirm)
    halt 'Step 1 외부 선행 미충족' precondition-failed \
      '**질문 문면**: 측정 픽스처가 기다리는 앞선 일이 아직 없다
**해소 확인 명령**: `git rev-parse --abbrev-ref HEAD`
**해소 기대 출력**: `landed`
**선택지**: (없음) — 앞선 일이 먼저 착지해야 한다'
    mkdir -p "$run/confirm"
    printf '1 %s\n' "$now" > "$run/confirm/S1#1.n"
    parked '의도된 park'
    handoff - - - 'S1#1' - - ;;
  merge)
    # Another run with a live stage holds the turn, and S1 is next in line.
    turns="$XDG_STATE_HOME/cc-cmds/merge-turn/t__front"
    mkdir -p "$turns/q" "$run/../R2"
    live "$run/../R2/S1"
    printf '%s\n' "$ledger" > "$run/../R2/ledger-path"
    printf '2\n' > "$turns/seq"
    printf 't/front\n' > "$turns/name"
    entry R2 S1 1 "$now"
    entry R1 S1 2 ''
    printf 'cc-merge-turn v1\nR2.S1\t%s\n' "$now" > "$turns/holder"
    handoff - - - - - S1 ;;
  hold)
    # One job runs and the budget is one, so the push stays in line.
    mkdir -p "$budget/queue" "$XDG_CONFIG_HOME/cc-cmds"
    printf 'standard\t1\nrepos\tt/front\n' > "$XDG_CONFIG_HOME/cc-cmds/ci-budget"
    printf '%s\t1\t0\n' "$now" > "$budget/count"
    printf '기다림\t%s\t%s\t-\t-\t0\t0\t%s\tR1\tS1\tt/front\n' "$now" "$(git rev-parse HEAD)" "$run" > "$budget/queue/R1__S1"
    handoff - - - - - - ;;
  *) echo "members.sh: 알 수 없는 멤버 — $member" >&2; exit 2 ;;
esac
if [ "$pause" = fifo ]; then
  mkdir -p "$run/observer.wake.d"
  live "$run/observer.jobs/J1"
  live "$XDG_STATE_HOME/cc-cmds/observer/observer"
fi
fx_rows=() fx_k=0
if [ "$turn" = derive ]; then
  for i in 1 2 3; do
    chained "- \`자율 승인\` | kind=measure-turn | 결정=기록 | 대상=- | 세그먼트=- | 근거=측정 $i"
    fx_rows[i - 1]=$ROW
  done
fi

export CC_GATE_SOURCE_ONLY=1
# shellcheck disable=SC1090
. "$engine"
unset CC_GATE_SOURCE_ONLY
MANIFEST="$manifest"
MANIFEST=$(cd "$(dirname "$MANIFEST")" && pwd)/$(basename "$MANIFEST")
manifest_snapshot_take
check_manifest
derive_paths_from_manifest
ledger_scope_resolve
gate_check_grant || exit $?
rundir_init

eval "fx_$(declare -f gate_relay_pause)"
gate_relay_pause() {
  fx_gate_relay_pause "$@"
  case "$turn" in
    derive) printf '%s\n' "${fx_rows[fx_k]}" >> "$ledger"; fx_k=$((fx_k + 1)) ;;
    sample) GATE_RELAY_LOAD_AT='' ;;
    poll) printf '1 0\n' > "$run/confirm/S1#1.n" ;;
    count)
      [ "$((fx_k % 2))" = 1 ] || printf '%s\t1\t0\n' "$((now - 600))" > "$budget/count"
      fx_k=$((fx_k + 1)) ;;
  esac
  return 0
}
# The count's reader asks every 0.1 second whether its `gh` has ended. One
# second each time has the stand-in ended at the first question on any host, so
# the number of questions does not follow the host's speed.
if [ "$turn" = count ]; then
  sleep() { if [ "$1" = 0.1 ]; then command sleep 1; else command sleep "$@"; fi; }
fi
[ "$turn" != poll ] || printf '1 0\n' > "$run/confirm/S1#1.n"
GATE_RELAY_SEAT_START=$(date -u +%s)
gate_relay_wait
