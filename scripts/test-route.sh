#!/usr/bin/env bash
# lint-bash-portability: self-skip
# 계정 라우터 `plugins/cc-cmds/orchestrator/route.sh` 의 시험.
#
# 드라이버는 인벤토리 기준선을 받은 런에서 스테이지마다 `route_resolve` 로 계정을
# 고른다. 이 파일은 그 판정 경로를 문맥 주입으로 돌리는 시험이고, 가드 절은 스위치를
# 1 로 뒤집은 스크래치 사본으로도 같은 단언이 초록인지 본다.
#
# 무엇을 왜 단언하는가:
#   정적 검사        — route.sh 가 있고 `run.sh` 소싱 뒤 `route_resolve` 가 정의된다.
#                      파일이 지워져도 소싱 줄은 비영만 내고 계속되므로 이 단언이 잡는다.
#                      이름 접두, 단독 진입 분기, pipefail 아래의 `| grep -q` 부재.
#   가드와 휴면 계약 — 가드 0·1 × 인벤토리 부재·유효·깨짐, 출하 값을 읽는 사례 하나,
#                      미리 심은 스위치, 해석기 네 단의 바이트 동일 행렬과 계약 (a)–(e),
#                      후행 개행과 잘못된 UTF-8 값, 해석기 한 번, 휴면 경로의 임대 입출력 0.
#                      이 절은 스위치를 1 로 뒤집은 스크래치 사본으로 한 번 더 돌고
#                      두 실행의 단언 수가 같아야 한다.
#   입력 판독        — 인벤토리 분류기의 사유별 거부, 사용량 두 신선도 층과 재정의,
#                      차용 기록의 여섯 상태와 무부작용·문맥 수집, 로그 프레임의
#                      필드·관측 시각·귀속, 판독 시점 병합과 그룹.
#   선택 규칙        — 부류 순위, 그룹 예약 전파, draining, 재개·유지·한도 회수, 후보
#                      없음, 교대, 마감, FIFO, 차용 기증자·그룹 배제와 좌석 표시.
#   예약 산술        — 정수 bp 경계, 창마다 독립인 `k`, 5시간 상한, `c` 의 낙하, 미지
#                      그룹 동시 1, 리셋이 돌려주지 않는 예약, 출하 상수의 전달.
#                      `k`·`c`·상한은 문맥으로 주입하고 출하 리터럴을 단언하지 않는다.
#   임대 표          — 세 상태와 처분, 대기 프리미티브, 생존 네 갈래, 반납·보유자 규칙,
#                      stale-깨짐, 모르는 kind, 키 인코더, 락과 거래 프로세스, 재검증과
#                      경합, 임대 쓰기 뒤 차용 재판독과 복원, 실패 경로, 지문의 TZ 고정.
#   관측 로그        — 계약 픽스처와 같은 키 순서, 판정된 그룹의 W7, WAIT·PARK 처분,
#                      쓸 수 없을 때와 락이 잡혔을 때의 봉투 불변, 보존 나이·크기 정리.
#   리셋권           — 계약 고정 입력의 바이트 해시, 버려질 한도(W7) 순서와 경계, 예비
#                      공급 대기의 자리·봉투·지명, 낡은 파일과 비정형 기록, 그 대기 행의
#                      원장 검사.
#   운용 단계        — cc-lane 과 나눠 쓰는 단계 계약 픽스처의 바이트 해시와 판독 사례,
#                      phase-read 의 경로·실패 모양, 봉투의 `order`, 쉼 정렬의 층·경계·
#                      σ7·unknown·붙든 계정, 문턱 비율의 측정·기본 갈래, 수집.
#   전역 충돌 린트   — 소스 줄 파생의 네 스크래치 트리와 case 갈래 머리 이름 추출.
#
# 격리: HOME·XDG_CONFIG_HOME·XDG_STATE_HOME·RUN_PACE_ROOT 를 $WORK 아래로 두고
# CLAUDE_CONFIG_DIR 을 지운다. `run.sh` 는 부분 셸에서 소싱만 하고 `bash` 로 부르지
# 않는다. 모음 끝에 실제 HOME 의 pace 디렉터리에 임대 표가 생기지 않았음을 본다.
#
# 부분 셸에서 난 단언도 세야 하므로 결과는 파일 한 줄씩으로 모은다.
#
# Usage: bash scripts/test-route.sh
#        TEST_ROUTE_QUIET=1 bash scripts/test-route.sh   # 실패와 요약만 출력

set -uo pipefail

# run.sh 를 소싱만 하고 드라이버로 돌리지 않지만, 소싱한 함수가 알림 경로에 닿는
# 날이 와도 배너가 사용자 화면에 가지 않도록 채널을 프로세스 수준에서 끈다.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"
TR_ORCH="$repo_root/plugins/cc-cmds/orchestrator"
TR_ROUTE="$TR_ORCH/route.sh"
# 소싱할 run.sh 는 이 한 변수에서 정한다. 가드 절은 이 경로와, 스위치를 뒤집은
# 스크래치 사본의 경로로 각각 한 번씩 돈다.
TR_RUN_SH="$TR_ORCH/run.sh"
TR_LINT="$script_dir/lint-harness-global-collisions.sh"
LEASE_SCHEMA='cc-cmds-lease v1'

TR_REAL_PACE="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace"
TR_REAL_PACE_EXISTED=0
[ -e "$TR_REAL_PACE" ] && TR_REAL_PACE_EXISTED=1
TR_REAL_LEASES_EXISTED=0
[ -e "$TR_REAL_PACE/leases" ] && TR_REAL_LEASES_EXISTED=1

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-route-test.XXXXXX")
TR_PIDS=""
tr_cleanup() {
  local p
  for p in $TR_PIDS; do kill "$p" 2>/dev/null; done
  chmod -R u+rwx "$WORK" 2>/dev/null
  rm -rf "$WORK"
}
trap tr_cleanup EXIT

export HOME="$WORK/home"
export XDG_CONFIG_HOME="$WORK/xdg-config"
export XDG_STATE_HOME="$WORK/state"
export RUN_PACE_ROOT="$WORK/state/cc-cmds/pace"
unset CLAUDE_CONFIG_DIR RUN_DIR
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME"

# 실측 1311(root 가 아닐 때). root 는 권한 사례를 건너뛴다.
ASSERTION_FLOOR=1104
RESULTS="$WORK/results"
SEEN="$WORK/seen"
# 고정 요청의 새 기동 입장 판정(첫 요청과 limit-reclaim·first-reject 재입장)의 봉투를 한
# 줄씩 모은다. 대여 절 끝의 단언이 그 가운데 대기가 하나도 없음을 본다. 잠금 경합의 짧은
# 재시도 대기와 재개 판정은 입장 판정이 아니라 모으지 않는다.
PINSEEN="$WORK/pinseen"
: > "$RESULTS"
: > "$SEEN"
: > "$PINSEEN"

ok()    { printf 'PASS\t%s\n' "$1" >> "$RESULTS"; [ -n "${TEST_ROUTE_QUIET:-}" ] || printf 'PASS: %s\n' "$1"; }
bad()   { printf 'FAIL\t%s\n' "$1" >> "$RESULTS"; printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
seen()  {
  printf '%s' "$1" | jq -r 'select(type == "object" and (.verdict | type) == "string")
    | "\(.verdict) \(.basis // .reason // "")"' >> "$SEEN" 2>/dev/null || true
}
# expect <이름> <JSON> <jq 식> — 식이 참이어야 한다. 봉투의 판정 토큰을 부류 포괄에 적는다.
expect() {
  if printf '%s' "$2" | jq -e "$3" >/dev/null 2>&1; then ok "$1"; else bad "$1" "$3 가 거짓: $2"; fi
  seen "$2"
}
pinrec() { printf '%s' "$1" | jq -c . >> "$PINSEEN"; }
# pexpect <이름> <JSON> <jq 식> — expect 와 같고, 봉투를 고정 입장 판정 목록에 더한다.
pexpect() { expect "$1" "$2" "$3"; pinrec "$2"; }
count_results() { local n; n=$(grep -c "^$1	" "$RESULTS" 2>/dev/null || true); printf '%s' "${n:-0}"; }
count_files() { local n=0 f; for f in "$1"/*.lease; do [ -e "$f" ] && n=$((n + 1)); done; printf '%s' "$n"; }

# 보유자 픽스처. 살아 있는 보유자는 부모가 거두지 않도록 떼어 낸 `wait_holder` 다 —
# 거두지 않은 자식은 죽어도 좀비로 남아 `kill -0` 과 `ps` 에 산 것처럼 보인다.
# 보유자는 시험 셸(WAIT_FIXTURE_OWNER)이 사는 동안 살고, 그 셸이 끝나면 스스로 끝나며,
# 시험이 보내는 `kill` 에는 곧 죽는다. 그래서 실행이 길어져도 마지막 단언까지 산다.
tr_spawn() { ( wait_holder >/dev/null 2>&1 & printf '%s' "$!" > "$WORK/spawn.pid" ); cat "$WORK/spawn.pid"; }
TR_HOLDER=$(tr_spawn)
TR_PIDS="$TR_PIDS $TR_HOLDER"
TR_HOLDER_FP=$( . "$TR_ORCH/liveness.sh"; TZ=UTC0 cc_proc_fingerprint "$TR_HOLDER" )
true &
TR_DEAD=$!
wait "$TR_DEAD" 2>/dev/null
TR_DEAD_FP='Thu Jan 1 00:00:00 1970'

NOW=$(date -u +%s)

# epoch → `touch -t` 형식(UTC). BSD 는 `date -r <초>`, GNU 는 `date -d @<초>`.
tr_stamp() { date -u -r "$1" +%Y%m%d%H%M.%S 2>/dev/null || date -u -d "@$1" +%Y%m%d%H%M.%S; }
tr_age() { TZ=UTC0 touch -t "$(tr_stamp "$2")" "$1"; }

tr_key() { ( . "$TR_ROUTE"; route__key "$1" "$2" ); }
tr_table_json() { ( . "$TR_ORCH/liveness.sh"; . "$TR_ROUTE"; route__table_read "$1" "${2:-}" ); }

# 주입 설정. 출하 상수와 같을 필요가 없고, 단언은 이 변수들로만 기대값을 만든다.
TK5=1; TK7=3; TKS=1
TC5=0.3; TC7=0.08; TC5_BP=3000; TC7_BP=800
TCAP=8000
TR5=$((TK5 * TC5_BP)); TR7=$((TK7 * TC7_BP))
RES_JSON="{\"five_hour\":$TR5,\"seven_day\":$TR7}"

TR_JQ='
def W($u; $r): {utilization: $u, resets_at_epoch: $r, observed_at_epoch: ($now - 60), source: "tracker"};
def A($id): {id: $id, config_dir: ("/h/.claude-" + $id), label: $id, interactive_reserved: false, unattended: "enabled", added_at: 0};
def UW($id; $w5; $w7): {id: $id, config_dir: ("/h/.claude-" + $id), login: "ok", status: "allowed", windows: {five_hour: $w5, seven_day: $w7}};
def UA($id; $u5; $u7): UW($id; W($u5; $now + 3600); W($u7; $now + 86400));
def UB($id; $b5; $b7): UA($id; $b5 / 10000; $b7 / 10000);
def RES: {five_hour: $r5, seven_day: $r7};
def LR($run; $lin; $acct; $kind; $res; $live; $seq):
  {schema: $schema, kind: $kind, run_id: $run, lineage: $lin, nonce: ("n-" + $run + "-" + $lin), seq: $seq,
   account: $acct, config_dir: ("/h/.claude-" + $acct), holders: [{pid: 1, fp: "x"}], granted_at_epoch: $now,
   live: $live, path: ("/t/" + $run + "+" + $lin + ".lease")}
  + (if $res == null then {} else {reservation_bp: $res} end)
  + (if $kind == "grant" then {admitted_as: "known", basis: "first", observed: "tracker@1"} else {} end);
def LG($run; $lin; $acct; $live): LR($run; $lin; $acct; "grant"; RES; $live; 1);
def base:
  {now: $now, request: {run_id: "r1", lineage: "S1", event: "first", kind: "implement"},
   inventory: {state: "valid", accounts: [A("a"), A("b")]},
   usage: {state: "valid", written_at_epoch: $now, publish_interval_s: 300, fresh: true,
           accounts: [UA("a"; 0.1; 0.1), UA("b"; 0.2; 0.2)]},
   frames: [], leases: {state: "valid", items: [], corrupt: [], stale_corrupt: []}, sticky: [],
   seat: {config_dir: "/seat"},
   config: {k: {default: {five_hour: $k5, seven_day: $k7}, shift: {five_hour: $ks, seven_day: $ks}},
            c: {five_hour: {default: $c5, by_kind: {}, by_group: {}}, seven_day: {default: $c7, by_kind: {}, by_group: {}}},
            cap_bp: $cap, ttl_s: {"stage-log": 1800, tracker: 1800, "oauth-usage": 1800}, file_stale_factor: 3},
   borrow_path: $bp,
   phase: {state: "valid", phase: "burst", until_epoch: ($now + 3600), burst_length_s: 28800}};
def ONLY($ids): .inventory.accounts = [$ids[] | A(.)];
def REQ($o): .request += $o;
def ITEMS($xs): .leases.items = $xs;
def USE($xs): .usage.accounts = $xs;
def BRW($st; $id; $dir): {state: $st, lane_config_dir: "/seat", donor: {id: $id, config_dir: $dir}};
def LEND($id): .borrow = BRW("borrowed"; $id; ("/h/.claude-" + $id));
# 사용 이력 기준점 하나: 계정, 주간 사용률, 리셋까지 초, 몇 초 전 관측. org_hash 는 그 계정의
# 사용량 행의 것이다.
def HIST($id; $u; $s; $ago):
  .history[$id] = {org_hash: ([.usage.accounts[] | select(.id == $id) | .org_hash][0] // null),
                   u: $u, resets_at: ($now + $s), observed_at: ($now - $ago)};
'
# 거래 문맥의 차용 기록 경로. 작업 디렉터리 아래의 없는 파일이라 재판독은 부재를 본다.
TR_NO_BORROW="$WORK/no-borrow/cc-lane/borrow.json"
ctx() {
  jq -cn --argjson now "$NOW" --arg schema "$LEASE_SCHEMA" \
    --argjson k5 "$TK5" --argjson k7 "$TK7" --argjson ks "$TKS" --argjson c5 "$TC5" --argjson c7 "$TC7" \
    --argjson cap "$TCAP" --argjson r5 "$TR5" --argjson r7 "$TR7" --arg bp "$TR_NO_BORROW" "$TR_JQ base | $1"
}
decide() { ctx "$1" | bash "$TR_ROUTE" decide; }
admit1() { ctx "$1" | bash "$TR_ROUTE" admit | jq -c --arg id "${2:-a}" '.[] | select(.account == $id)'; }
classify() { ctx "$1" | bash "$TR_ROUTE" classify; }
# txn <표> <문맥 필터> [추가 인자…] — 살아 있는 보유자 하나로 거래 프로세스를 돌린다.
txn() {
  local t="$1" f="$2"
  shift 2
  ctx "$f" | bash "$TR_ROUTE" lease-txn --table "$t" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" "$@"
}
# put_lease <표> <run> <lineage> <kind> <계정> <예약 JSON|null> <pid> <fp> [seq] [nonce]
put_lease() {
  local t="$1" key
  key=$(tr_key "$2" "$3") || return 1
  mkdir -p "$t"
  jq -cn --arg schema "$LEASE_SCHEMA" --arg run "$2" --arg lin "$3" --arg kind "$4" --arg acct "$5" \
    --argjson res "$6" --argjson pid "$7" --arg fp "$8" --argjson seq "${9:-1}" --arg nonce "${10:-n-$2-$3}" \
    --argjson now "$NOW" \
    '{schema: $schema, kind: $kind, run_id: $run, lineage: $lin, nonce: $nonce, seq: $seq, account: $acct,
      config_dir: ("/h/.claude-" + $acct), holders: [{pid: $pid, fp: $fp}], granted_at_epoch: $now}
     + (if $res == null then {} else {reservation_bp: $res} end)
     + (if $kind == "grant" then {admitted_as: "known", basis: "first", observed: "tracker@1"} else {} end)' \
    > "$t/$key.lease"
}
live_lease() { put_lease "$1" "$2" "$3" grant "$4" "$RES_JSON" "$TR_HOLDER" "$TR_HOLDER_FP" "${5:-1}" "${6:-n-$2-$3}"; }
dead_lease() { put_lease "$1" "$2" "$3" grant "$4" "$RES_JSON" "$TR_DEAD" "$TR_DEAD_FP" "${5:-1}" "${6:-n-$2-$3}"; }

# 시험 전용 래퍼. route.sh 를 소싱하고 교차 지점을 환경이 준 조각으로 바꾼 뒤
# 분배기를 부른다. 이 갈래는 시험 파일에만 있다 — route.sh 는 환경으로 여는 시험
# 갈래를 두지 않는다.
WRAP="$WORK/wrap.sh"
cat > "$WRAP" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
. "$TRH_ORCH/liveness.sh"
. "$TRH_ORCH/route.sh"
. "$TRH_WAIT_FIXTURE"
trh_e() { wait_until test -e "$1"; }
trh_s() { wait_until test -s "$1"; }
route__hook_locked() { eval "${TRH_LOCKED:-:}"; }
route__hook_listed() { eval "${TRH_LISTED:-:}"; }
route__hook_decided() { eval "${TRH_DECIDED:-:}"; }
route__hook_written() { eval "${TRH_WRITTEN:-:}"; }
route__hook_revalidate() { eval "${TRH_REVALIDATE:-:}"; }
if [ -n "${TRH_NOLOCK:-}" ]; then
  route__lock_acquire() { : "${1:-}" "${2:-}"; ROUTE_LOCK_DIR=""; return 0; }
fi
if [ -n "${TRH_FP_EMPTY_PID:-}" ]; then
  route__fp() { [ "$1" = "$TRH_FP_EMPTY_PID" ] && return 0; TZ=UTC0 cc_proc_fingerprint "$1"; }
fi
case "${TRH_REVAL:-}" in
  fail) route__revalidate() { return 1; } ;;
  tiebreak)
    eval "trh_revalidate_real() $(declare -f route__revalidate | sed '1d')"
    route__revalidate() {
      trh_revalidate_real "$@" && return 0
      local key
      key="$(route__key "$(printf '%s' "$3" | jq -r .run_id)" "$(printf '%s' "$3" | jq -r .lineage)").lease"
      printf '%s' "$2" | jq -e --argjson r "$3" --arg k "$key" \
        '[.items[] | select(.live == true and .kind == "grant" and .account == $r.account)
          | [.granted_at_epoch, (.path | sub("^.*/"; ""))]] | min == [$r.granted_at_epoch, $k]' >/dev/null
    } ;;
esac
route__main "$@"
EOF
export TRH_ORCH="$TR_ORCH"
export TRH_WAIT_FIXTURE="$repo_root/scripts/wait-fixture.sh"

# "락을 기다리지 않는다" 를 재는 자리의 래퍼. 입장·보유 대기 예산을 소싱 전에 readonly
# 1200초로 둬서, 락을 기다리는 회귀는 짧은 예산에 끝나 통과하지 않고 공용 기다림의
# 상한에 걸린다. 첫 인자가 run 이면 둘째 인자의 run.sh 를 소싱하고 나머지 인자를
# 명령으로 부르고, 아니면 route.sh 의 서브커맨드로 넘긴다.
TR_WRAPL="$WORK/wrap-long-lock.sh"
cat > "$TR_WRAPL" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
readonly ROUTE_LEASE_LOCK_WAIT_S=1200 ROUTE_LEASE_HOLD_WAIT_S=1200
case "${1:-}" in
  run)
    rs="$2"
    shift 2
    CC_ORCH_SOURCE_ONLY=1
    . "$rs" 2>/dev/null
    set +e
    "$@" ;;
  *)
    . "$TRH_ORCH/liveness.sh"
    . "$TRH_ORCH/route.sh" 2>/dev/null
    route__main "$@" ;;
esac
EOF

# tr_bg_call <표준 출력> <표준 오류> <명령…> — 호출을 배경으로 띄우고 끝날 때까지
# 공용 기다림으로 본다. 종료 코드는 TR_BG_RC 에 두고, 상한 안에 끝나지 않으면 그
# 프로세스를 끊고 TR_BG_RC 를 `상한` 으로 둔다.
_tr_bg_gone() { ! kill -0 "$1" 2>/dev/null; }
tr_bg_call() {
  local o="$1" e="$2" p
  shift 2
  "$@" >"$o" 2>"$e" &
  p=$!
  TR_PIDS="$TR_PIDS $p"
  if wait_until _tr_bg_gone "$p"; then
    TR_BG_RC=0
    wait "$p" || TR_BG_RC=$?
  else
    kill "$p" 2>/dev/null
    wait "$p" 2>/dev/null
    TR_BG_RC=상한
  fi
}

# ===========================================================================
# 정적 검사
# ===========================================================================
if [ -f "$TR_ROUTE" ]; then ok "route.sh 가 있다"; else bad "route.sh 가 있다" "$TR_ROUTE"; fi

got=$( CC_ORCH_SOURCE_ONLY=1; . "$TR_RUN_SH"; set +e; declare -F route_resolve run_routed )
check "run.sh 소싱 뒤 route_resolve 와 run_routed 가 정의된다" "$got" "route_resolve
run_routed"

rc=0; env PATH=/usr/bin:/bin bash -n "$TR_ROUTE" || rc=$?
check "정화한 PATH 아래 bash -n route.sh" "$rc" 0

got=$(grep -n -E 'grep[[:space:]]+(-[A-Za-z]*q|--quiet)' "$TR_ROUTE" || true)
check "route.sh 에 pipefail 아래 소비되는 grep -q 가 없다" "$got" ""

got=$(grep -n -E '^[A-Za-z_][A-Za-z0-9_]*\(\)' "$TR_ROUTE" | grep -v -E ':route_' || true)
check "route.sh 의 함수 정의는 모두 route_ 접두" "$got" ""

want=$(grep -o -E '^route_[A-Za-z0-9_]*\(\)' "$TR_ROUTE" | sed 's/()$//' | sort -u)
got=$( CC_ORCH_SOURCE_ONLY=1; . "$TR_RUN_SH"; set +e; declare -F | awk '{print $3}' | grep '^route_' | sort -u )
check "run.sh 소싱 뒤 route_ 함수는 route.sh 가 정의한 것뿐" "$got" "$want"

mkdir -p "$WORK/standalone"
got=$( cd "$WORK/standalone" && . "$TR_ROUTE" 2>&1 )
check "route.sh 를 소싱하면 아무것도 출력하지 않는다" "$got" ""
check "route.sh 를 소싱하면 파일을 만들지 않는다" "$(ls -A "$WORK/standalone")" ""
check "단독 진입 lineage 는 .retry 를 모두 뗀다" "$(bash "$TR_ROUTE" lineage S1.retry.retry)" "S1"
rc=0; bash "$TR_ROUTE" no-such-subcommand >/dev/null 2>&1 || rc=$?
check "모르는 서브커맨드는 rc 2" "$rc" 2

# 린트의 게이트 쪽 이름 추출을 route.sh 하나에 적용한다. 하니스에 route.sh 의
# 모든 `NAME=` 철자를 대입해 두면 보고되는 충돌이 곧 추출된 이름 전부다.
R19="$WORK/r19"
mkdir -p "$R19/scripts" "$R19/plugins/cc-cmds/orchestrator"
cp "$TR_ROUTE" "$R19/plugins/cc-cmds/orchestrator/route.sh"
{
  printf '%s\n' '#!/usr/bin/env bash' 'export GATE="$root/gate.sh"'
  grep -o -E '[A-Z][A-Z0-9_]*=' "$TR_ROUTE" | sort -u | sed 's/=$/=x/'
} > "$R19/scripts/test-gate.sh"
ROOT="$R19" GATE_FILES="plugins/cc-cmds/orchestrator/route.sh" bash "$TR_LINT" >"$WORK/r19.out" 2>"$WORK/r19.err"
names=$(sed -n 's#^FAIL: \[충돌\] \([^ ]*\) — .*$#\1#p' "$WORK/r19.err" | sort -u)
check "린트 G 추출이 route.sh 에서 ROUTE_ 아닌 이름을 내지 않는다" "$(printf '%s\n' "$names" | grep -v -E '^(ROUTE_|$)' || true)" ""
case " $(printf '%s ' $names)" in
  *" ROUTE_K_SEVEN_DAY "*) ok "린트 G 추출이 case 갈래 머리 뒤 readonly 상수를 읽는다" ;;
  *) bad "린트 G 추출이 case 갈래 머리 뒤 readonly 상수를 읽는다" "추출: $names" ;;
esac

# ===========================================================================
# 가드와 휴면 계약. 한 run.sh 경로를 받아 돌고, 스크래치 사본으로 다시 돈다.
# ===========================================================================
tr_in_run() {
  # tr_in_run <run.sh> <함수> [인자…] — run.sh 를 부분 셸에서 소싱하고 시험 함수를 부른다.
  local rs="$1"
  shift
  (
    CC_ORCH_SOURCE_ONLY=1
    . "$rs"
    set +e
    TR_CUR_RUN_SH="$rs"
    "$@"
  )
}

tr_req() { printf '{"run_id":"r1","lineage":"S1","event":"first","kind":"implement","holders":[%s]}' "$TR_HOLDER"; }
tr_dormant() { jq -cn --arg d "$1" '{verdict: "GRANT", basis: "single-seat", account: null, config_dir: $d, dormant: true}'; }

tr_write_inv() {
  # tr_write_inv <absent|valid|corrupt|noenabled> <파일>
  case "$1" in
    absent) rm -f "$2" ;;
    corrupt) printf '{"schema":' > "$2" ;;
    valid|noenabled)
      jq -cn --arg h "$HOME" --arg u "$( [ "$1" = valid ] && printf enabled || printf disabled )" \
        '{schema: "cc-lane-accounts v1", accounts: [{id: "a", config_dir: ($h + "/.claude-a"), label: "a",
          interactive_reserved: false, unattended: $u, added_at: 0}]}' > "$2" ;;
  esac
}

tr_g_cells() {
  local lb="$1" b="$2" st g rc out ans
  unset CLAUDE_CONFIG_DIR
  export XDG_STATE_HOME="$b/state"
  mkdir -p "$XDG_STATE_HOME"
  check "$lb: 휴면 봉투의 모양" "$(route__dormant /x)" '{"verdict":"GRANT","basis":"single-seat","account":null,"config_dir":"/x","dormant":true}'
  for st in absent valid corrupt; do
    export RUN_DIR="$b/cells-$st"
    mkdir -p "$RUN_DIR"
    tr_write_inv "$st" "$RUN_DIR/inventory.json"
    ans=$(resolve_account)
    for g in 0 1; do
      export RUN_PACE_ROOT="$b/pace-$st-$g"
      rc=0
      out=$(route__resolve_as "$g" "$(tr_req)" 2>/dev/null) || rc=$?
      case "$g/$st" in
        0/*|1/absent) check "$lb: 가드 ${g}·인벤토리 $st → 휴면 봉투" "$rc:$out" "0:$(tr_dormant "$ans")" ;;
        1/valid) expect "$lb: 가드 1·인벤토리 유효 → 활성 경로" "$out" \
          '.verdict == "GRANT" and .dormant == false and .account == "a" and .basis == "first"' ;;
        1/corrupt) expect "$lb: 가드 1·인벤토리 깨짐 → PARK inventory-corrupt" "$out" \
          '.verdict == "PARK" and .reason == "inventory-corrupt" and .recovery == "cc-lane account check"' ;;
      esac
      seen "$out"
    done
  done
  export RUN_DIR="$b/cells-noenabled"
  mkdir -p "$RUN_DIR"
  tr_write_inv noenabled "$RUN_DIR/inventory.json"
  export RUN_PACE_ROOT="$b/pace-noenabled"
  out=$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)
  expect "$lb: enabled 없는 유효 인벤토리 → PARK no-enabled-account" "$out" '.verdict == "PARK" and .reason == "no-enabled-account"'
  check "$lb: 활성 거래가 끝난 뒤 락이 남지 않는다" "$(ls -A "$b/pace-valid-1/leases" | grep -c '^\.lock$' || true)" 0

  # 차용 표시. 둘째 인자는 판독기의 정규형이다.
  local d0 bx='{"state":"borrowed","lane_config_dir":"/x","donor":{"id":"u3","config_dir":"/h/.claude-u3"}}'
  d0='{"verdict":"GRANT","basis":"single-seat","account":null,"config_dir":"/x","dormant":true}'
  check "$lb: 휴면 봉투의 차용 표시" "$(route__dormant /x "$bx")" "${d0%\}},\"borrow\":{\"state\":\"borrowed\",\"donor\":\"u3\"}}"
  check "$lb: 다른 lane 의 기록은 표시하지 않는다" \
    "$(route__dormant /x '{"state":"borrowed","lane_config_dir":"/y","donor":{"id":"u3","config_dir":"/h/.claude-u3"}}')" "$d0"
  check "$lb: 끝 슬래시 좌석은 lane 과 다르다" "$(route__dormant "/x/" "$bx")" "$(route__dormant "/x/")"
  check "$lb: 손상 기록의 휴면 표시" "$(route__dormant /x '{"state":"corrupt"}')" "${d0%\}},\"borrow\":{\"state\":\"corrupt\",\"donor\":null}}"
  check "$lb: 파싱되지 않는 둘째 인자는 표시하지 않는다" "$(route__dormant /x 'not-json')" "$d0"
  check "$lb: 빈 둘째 인자는 표시하지 않는다" "$(route__dormant /x '')" "$d0"
  # 해석 경로. 매트릭스와 다른 상태 루트에 기록을 두고 해석기의 답을 lane 으로 쓴다.
  local erc grc
  export RUN_DIR="$b/cells-borrow" XDG_STATE_HOME="$b/bstate"
  mkdir -p "$RUN_DIR" "$XDG_STATE_HOME/cc-lane"
  erc=0; ans=$(resolve_account 2>"$b/b.e.err") || erc=$?
  jq -cn --arg l "$ans" '{schema: "cc-lane-borrow v1", state: "intent", lane_config_dir: $l, donor: {id: "u3", config_dir: "/h/.claude-u3"}}' \
    > "$XDG_STATE_HOME/cc-lane/borrow.json"
  grc=0; out=$(route__resolve_as 0 "$(tr_req)" 2>"$b/b.g.err") || grc=$?
  expect "$lb: 해석 경로의 휴면 봉투에 차용 표시" "$out" '.dormant == true and .borrow == {state: "intent", donor: "u3"}'
  check "$lb: 해석 경로의 rc·표준 오류는 해석기와 같다" "$grc|$(sed 's/^[^ ]* //' "$b/b.g.err")" "$erc|$(sed 's/^[^ ]* //' "$b/b.e.err")"
  # 경로를 유도할 수 없는 환경. 해석기는 1단으로 선다.
  for st in nohome relxdg; do
    (
      export CLAUDE_CONFIG_DIR="$b/cfg-$st"
      if [ "$st" = nohome ]; then unset XDG_STATE_HOME; export HOME=''; else export XDG_STATE_HOME=rel; fi
      erc=0; resolve_account >/dev/null 2>"$b/u-$st.e.err" || erc=$?
      grc=0; route__resolve_as 0 "$(tr_req)" >"$b/u-$st.g.out" 2>"$b/u-$st.g.err" || grc=$?
      printf '%s %s' "$grc" "$erc" > "$b/u-$st.rc"
    )
    expect "$lb: 경로 유도 불가($st)의 휴면 봉투는 손상 표시" "$(cat "$b/u-$st.g.out")" '.dormant == true and .borrow == {state: "corrupt", donor: null}'
    check "$lb: 경로 유도 불가($st)의 rc·표준 오류는 해석기와 같다" \
      "$(cut -d' ' -f1 "$b/u-$st.rc")|$(sed 's/^[^ ]* //' "$b/u-$st.g.err")" "$(cut -d' ' -f2 "$b/u-$st.rc")|$(sed 's/^[^ ]* //' "$b/u-$st.e.err")"
  done
}

tr_tier() {
  # tr_tier <단> <디렉터리> — 해석기의 한 단을 세운다. 2x·3x 는 비-디렉터리 기록이다.
  local d="$2"
  unset CLAUDE_CONFIG_DIR
  export RUN_DIR="$d/run" XDG_CONFIG_HOME="$d/xdg" XDG_STATE_HOME="$d/state"
  export RUN_PACE_ROOT="$d/state/cc-cmds/pace"
  mkdir -p "$RUN_DIR" "$XDG_CONFIG_HOME/cc-cmds" "$XDG_STATE_HOME"
  case "$1" in
    1) export CLAUDE_CONFIG_DIR="$HOME/.claude-x y/" ;;
    2) mkdir -p "$HOME/.claude-t2"; printf '%s\n' "$HOME/.claude-t2" > "$RUN_DIR/config-dir" ;;
    3) mkdir -p "$HOME/.claude-t3"; printf '%s\n' "$HOME/.claude-t3" > "$XDG_CONFIG_HOME/cc-cmds/config-dir" ;;
    4) ;;
    2x) printf '%s\n' "$d/not-a-dir" > "$RUN_DIR/config-dir" ;;
    3x) printf '%s\n' "$d/not-a-dir" > "$XDG_CONFIG_HOME/cc-cmds/config-dir" ;;
  esac
}

tr_contract() {
  # tr_contract <이름> <디렉터리> — 가드 0 의 휴면 경로가 계약 (a)–(e) 를 지키는지.
  local n="$1" d="$2" erc=0 grc=0 eout gv
  eout=$(resolve_account 2>"$d/e.err") || erc=$?
  route__resolve_as 0 "$(tr_req)" >"$d/g.out" 2>"$d/g.err" || grc=$?
  check "$n (a) rc" "$grc" "$erc"
  if [ "$erc" = "0" ]; then
    gv=$(route__resolve_as 0 "$(tr_req)" 2>/dev/null | jq -j '.config_dir')
    check "$n (b) 치환 값" "$gv" "$eout"
  else
    check "$n (c) 빈 표준 출력" "$(wc -c < "$d/g.out" | tr -d ' ')" 0
  fi
  check "$n (d) 표준 오류" "$(sed 's/^[^ ]* //' "$d/g.err")" "$(sed 's/^[^ ]* //' "$d/e.err")"
  check "$n (e) 상태 루트" "$(find "$XDG_STATE_HOME" -mindepth 1 | sed -n '1p')" ""
}

tr_g_matrix() {
  local lb="$1" b="$2" tier st d rc out eout gv
  mkdir -p "$b"
  for tier in 1 2 3 4 2x 3x; do
    for st in absent valid corrupt; do
      d="$b/$tier-$st"
      tr_tier "$tier" "$d"
      tr_write_inv "$st" "$RUN_DIR/inventory.json"
      tr_contract "$lb: 단 ${tier}·인벤토리 $st" "$d"
    done
  done

  # 후행 개행 값: 치환 값은 같고 날 표준 출력은 다르다.
  d="$b/nl"
  tr_tier 4 "$d"
  export CLAUDE_CONFIG_DIR="$HOME/.claude-nl
"
  eout=$(resolve_account)
  gv=$(route__resolve_as 0 "$(tr_req)" | jq -j '.config_dir')
  check "$lb: 후행 개행 값의 치환 값이 같다" "$gv" "$eout"
  route__resolve_as 0 "$(tr_req)" > "$d/raw-g"
  resolve_account > "$d/raw-e"
  if cmp -s "$d/raw-g" "$d/raw-e"; then bad "$lb: 후행 개행 값의 날 표준 출력이 다르다" "같았다"
  else ok "$lb: 후행 개행 값의 날 표준 출력이 다르다"; fi

  # 잘못된 UTF-8 1단 값: 계약의 예외 칸.
  d="$b/badutf"
  tr_tier 4 "$d"
  CLAUDE_CONFIG_DIR=$(printf 'a\377b')
  export CLAUDE_CONFIG_DIR
  rc=0
  route__resolve_as 0 "$(tr_req)" >"$d/out" 2>"$d/err" || rc=$?
  check "$lb: 잘못된 UTF-8 값 → rc 1" "$rc" 1
  check "$lb: 잘못된 UTF-8 값 → 빈 표준 출력" "$(wc -c < "$d/out" | tr -d ' ')" 0
  check "$lb: 잘못된 UTF-8 값 → 경고 한 줄" "$(grep -c '' "$d/err")" 1
  check "$lb: 잘못된 UTF-8 값의 경고 문면" "$(grep -c '바이트 그대로 실을 수 없다' "$d/err")" 1
  unset CLAUDE_CONFIG_DIR

  # 독이 든 표에서도 휴면 호출은 표를 건드리지 않는다. 락은 살아 있는 보유자가 쥐고,
  # 호출은 대기 예산을 1200초로 둔 래퍼에서 돈다 — 락을 기다리는 회귀는 공용 기다림의
  # 상한에 걸린다.
  for st in absent valid corrupt; do
    d="$b/poison-$st"
    tr_tier 4 "$d"
    tr_write_inv "$st" "$RUN_DIR/inventory.json"
    mkdir -p "$RUN_PACE_ROOT/leases/.lock"
    printf 'not json\n' > "$RUN_PACE_ROOT/leases/bad.lease"
    printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$RUN_PACE_ROOT/leases/.lock/owner"
    tr_age "$RUN_PACE_ROOT/leases/bad.lease" 978307200
    tr_age "$RUN_PACE_ROOT/leases/.lock/owner" 978307200
    tr_age "$RUN_PACE_ROOT/leases/.lock" 978307200
    tr_age "$RUN_PACE_ROOT/leases" 978307200
    : > "$d/marker"
    eout=$(resolve_account)
    tr_bg_call "$d/poison.out" /dev/null bash "$TR_WRAPL" run "$TR_CUR_RUN_SH" route__resolve_as 0 "$(tr_req)"
    rc=$TR_BG_RC
    gv=$(jq -j '.config_dir' < "$d/poison.out" 2>/dev/null)
    if [ "$rc" != 상한 ]; then ok "$lb: 독이 든 표·인벤토리 $st — 락 대기 없이 끝난다"
    else bad "$lb: 독이 든 표·인벤토리 $st — 락 대기 없이 끝난다" "공용 기다림의 상한 안에 끝나지 않았다"; fi
    check "$lb: 독이 든 표·인벤토리 $st — rc" "$rc" 0
    check "$lb: 독이 든 표·인벤토리 $st — 설정 디렉터리" "$gv" "$eout"
    check "$lb: 독이 든 표·인벤토리 $st — 바뀐 파일 없음" "$(find "$RUN_PACE_ROOT" -newer "$d/marker" | sed -n '1p')" ""
  done
}

tr_g_once() {
  local lb="$1" b="$2" st g n rc out
  mkdir -p "$b"
  resolve_account() { printf 'x' >> "$TRG_COUNT"; printf '%s' "$HOME/.claude"; }
  for st in absent valid corrupt noenabled; do
    export RUN_DIR="$b/run-$st"
    mkdir -p "$RUN_DIR"
    tr_write_inv "$st" "$RUN_DIR/inventory.json"
    for g in 0 1; do
      export RUN_PACE_ROOT="$b/pace-$st-$g"
      TRG_COUNT="$b/count-$st-$g"
      : > "$TRG_COUNT"
      route__resolve_as "$g" "$(tr_req)" >/dev/null 2>&1
      n=$(wc -c < "$TRG_COUNT" | tr -d ' ')
      check "$lb: 가드 ${g}·인벤토리 $st — 해석기 한 번" "$n" 1
    done
  done
  resolve_account() { printf 'x' >> "$TRG_COUNT"; return 3; }
  for g in 0 1; do
    export RUN_DIR="$b/run-valid" RUN_PACE_ROOT="$b/pace-fail-$g"
    TRG_COUNT="$b/count-fail-$g"
    : > "$TRG_COUNT"
    rc=0
    out=$(route__resolve_as "$g" "$(tr_req)" 2>/dev/null) || rc=$?
    check "$lb: 가드 $g — 해석기 실패의 rc 와 빈 출력" "$rc:$out" "3:"
    check "$lb: 가드 $g — 실패해도 해석기 한 번" "$(wc -c < "$TRG_COUNT" | tr -d ' ')" 1
  done
}

tr_g_shipped() {
  # 런마다의 판정: 기록 `1` 인 런에서만 route_resolve 가 활성 답을 낸다. route.sh 만
  # 소싱한 셸은 기록이 있어도 휴면이다.
  local lb="$1" b="$2" rec x y
  export RUN_PACE_ROOT="$b/pace"
  for rec in none 0 1; do
    export RUN_DIR="$b/run-$rec"
    mkdir -p "$RUN_DIR"
    tr_write_inv corrupt "$RUN_DIR/inventory.json"
    [ "$rec" = none ] || printf '%s\n' "$rec" > "$RUN_DIR/routing-guard"
    x=$(route_resolve "$(tr_req)" 2>/dev/null)
    y=$(route__resolve_as "$( [ "$rec" = 1 ] && printf 1 || printf 0 )" "$(tr_req)" 2>/dev/null)
    check "$lb: 런 기록 $rec 의 route_resolve 와 명시 가드가 같다" "$x" "$y"
    seen "$x"
  done
  x=$( unset -f run_routed; route_resolve "$(tr_req)" 2>/dev/null )
  check "$lb: run_routed 없는 셸은 기록 1 의 런에서도 휴면 답" "$x" "$(route__resolve_as 0 "$(tr_req)" 2>/dev/null)"
}

tr_g_lent() {
  # 대여 좌석 고정의 진입. fleet 이 대여 레인으로 띄운 런은 런 디렉터리에 `fleet-lane`
  # 기록을 두고, 라우팅되지 않으면 좌석을 쓰지 않는다.
  local lb="$1" b="$2" rec want out rc g
  unset CLAUDE_CONFIG_DIR
  export XDG_STATE_HOME="$b/state" RUN_PACE_ROOT="$b/pace"
  mkdir -p "$XDG_STATE_HOME"
  for rec in none 0 1; do
    export RUN_DIR="$b/run-$rec"
    mkdir -p "$RUN_DIR"
    tr_write_inv valid "$RUN_DIR/inventory.json"
    [ "$rec" = none ] || printf '%s\n' "$rec" > "$RUN_DIR/routing-guard"
    printf 'cc\n' > "$RUN_DIR/fleet-lane"
    rc=0; out=$(routing_guard_check) || rc=$?
    if [ "$rec" = 1 ]; then want="0:"
    else want="1:대여 좌석 미라우팅 — 런 기록 $( [ "$rec" = none ] && printf 없음 || printf '%s' "$rec" ), fleet-lane 기록 있음"; fi
    check "$lb: fleet-lane·런 기록 $rec 의 라우팅 가드" "$rc:$out" "$want"
  done
  export RUN_DIR="$b/run-dormant"
  mkdir -p "$RUN_DIR"
  printf 'cc\n' > "$RUN_DIR/fleet-lane"
  local unr_inv='.verdict == "PARK" and .reason == "lent-seat-unrouted" and .why == null and (.recovery | contains("인벤토리 무효"))'
  for g in 0 1; do
    out=$(route__resolve_as "$g" "$(tr_req)" 2>/dev/null)
    expect "$lb: fleet-lane·가드 ${g}·인벤토리 부재 → PARK lent-seat-unrouted, fleet-lane 계정" "$out" "$unr_inv and .account == \"cc\""
  done
  : > "$RUN_DIR/fleet-lane"
  expect "$lb: 빈 fleet-lane·인벤토리 부재 → PARK lent-seat-unrouted, 계정 null" "$(route__resolve_as 0 "$(tr_req)" 2>/dev/null)" \
    "$unr_inv and .account == null and has(\"account\")"
  printf 'cc\n' > "$RUN_DIR/fleet-lane"
  tr_write_inv corrupt "$RUN_DIR/inventory.json"
  expect "$lb: fleet-lane·가드 0·인벤토리 깨짐 → PARK lent-seat-unrouted, fleet-lane 계정" "$(route__resolve_as 0 "$(tr_req)" 2>/dev/null)" \
    "$unr_inv and .account == \"cc\""
  printf ' cc \nzz\n' > "$RUN_DIR/fleet-lane"
  expect "$lb: fleet-lane·가드 1·인벤토리 깨짐 → PARK inventory-corrupt, fleet-lane 첫 줄 계정" "$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)" \
    '.verdict == "PARK" and .reason == "inventory-corrupt" and .recovery == "cc-lane account check" and .account == "cc" and .why == null'
  expect "$lb: pin_lane·가드 1·인벤토리 깨짐 → PARK inventory-corrupt, pin_lane 계정" \
    "$(route__resolve_as 1 "$(tr_req | jq -c '. + {pin_lane: "zz"}')" 2>/dev/null)" \
    '.verdict == "PARK" and .reason == "inventory-corrupt" and .account == "zz" and .why == null'
  printf 'cc\n' > "$RUN_DIR/fleet-lane"
  rm -f "$RUN_DIR/fleet-lane"
  check "$lb: fleet-lane 없음 → 휴면 봉투" "$(route__resolve_as 0 "$(tr_req)" 2>/dev/null)" "$(tr_dormant "$(resolve_account)")"
  # 고정 계정이 인벤토리에 없는 활성 경로.
  export RUN_DIR="$b/run-active"
  mkdir -p "$RUN_DIR"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  printf 'cc\n' > "$RUN_DIR/fleet-lane"
  expect "$lb: fleet-lane·가드 1·고정 계정 없는 인벤토리 → PARK lent-seat-unrouted, 등록 안내" "$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)" \
    '.verdict == "PARK" and .reason == "lent-seat-unrouted" and .account == "cc" and (.recovery | contains("인벤토리에 없다"))'
  # 문맥의 좌석. 기록이 없으면 오늘의 바이트, 있으면 첫 줄, 비었으면 어느 계정과도 맞지 않는 값.
  rm -f "$RUN_DIR/fleet-lane"
  check "$lb: fleet-lane 없음 → 문맥 seat 는 오늘과 같다" "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat"}'
  printf ' cc \nzz\n' > "$RUN_DIR/fleet-lane"
  check "$lb: fleet-lane 첫 줄 → seat.lane" "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat","lane":"cc"}'
  : > "$RUN_DIR/fleet-lane"
  check "$lb: 빈 fleet-lane → 맞는 계정 없는 고정" "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat","lane":"-"}'
  # 요청 단위 고정. 요청의 `pin_lane` 은 런 단위 `fleet-lane` 보다 먼저 `seat.lane` 이 되고,
  # 없는 요청의 문맥은 오늘과 같다. 고정 판정 자체는 아래 `대여-고정` 절이 `seat.lane` 으로
  # 덮는다 — 이 절은 그 값이 요청에서 오는지만 본다.
  local preq
  preq=$(tr_req | jq -c '. + {kind: "visual-publish", pin_lane: " cc "}')
  check "$lb: pin_lane·빈 fleet-lane → pin_lane 이 seat.lane" "$(route_gather_context "$preq" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat","lane":"cc"}'
  printf 'zz\n' > "$RUN_DIR/fleet-lane"
  check "$lb: pin_lane 은 fleet-lane 보다 먼저" "$(route_gather_context "$preq" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat","lane":"cc"}'
  rm -f "$RUN_DIR/fleet-lane"
  check "$lb: pin_lane 만 있어도 seat.lane" "$(route_gather_context "$preq" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat","lane":"cc"}'
  check "$lb: pin_lane 없는 요청의 문맥 seat 는 오늘과 같다" "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat"}'
  check "$lb: 빈 pin_lane 은 고정이 아니다" \
    "$(route_gather_context "$(tr_req | jq -c '. + {pin_lane: ""}')" /seat 2>/dev/null | jq -c '.seat')" '{"config_dir":"/seat"}'
  # 고정의 출처. 요청의 `pin_lane` 과 함께 온 `host`·`run-record` 만 `seat.pin_source` 가
  # 되고, 다른 값이나 `pin_lane` 없는 요청, `fleet-lane` 에서 얻은 고정에는 출처가 없다.
  local row
  for row in '{"pin_lane":" a ","pin_source":"host"}|host' '{"pin_lane":"a","pin_source":"run-record"}|run-record' \
             '{"pin_lane":"a","pin_source":"seat"}|' '{"pin_source":"host"}|' '{"pin_lane":" ","pin_source":"host"}|' \
             '{"pin_lane":"a"}|' 'not-json|'; do
    check "$lb: route__pin_source_of ${row%|*} → '${row##*|}'" "$(route__pin_source_of "${row%|*}")" "${row##*|}"
  done
  check "$lb: pin_lane·pin_source host → seat.pin_source" \
    "$(route_gather_context "$(printf '%s' "$preq" | jq -c '. + {pin_source: "host"}')" /seat 2>/dev/null | jq -c '.seat')" \
    '{"config_dir":"/seat","lane":"cc","pin_source":"host"}'
  check "$lb: pin_lane·pin_source run-record → seat.pin_source" \
    "$(route_gather_context "$(printf '%s' "$preq" | jq -c '. + {pin_source: "run-record"}')" /seat 2>/dev/null | jq -c '.seat')" \
    '{"config_dir":"/seat","lane":"cc","pin_source":"run-record"}'
  check "$lb: 알 수 없는 pin_source 는 싣지 않는다" \
    "$(route_gather_context "$(printf '%s' "$preq" | jq -c '. + {pin_source: "seat"}')" /seat 2>/dev/null | jq -c '.seat')" \
    '{"config_dir":"/seat","lane":"cc"}'
  printf 'cc\n' > "$RUN_DIR/fleet-lane"
  check "$lb: fleet-lane 고정은 pin_source 가 있어도 출처가 없다" \
    "$(route_gather_context "$(tr_req | jq -c '. + {pin_source: "host"}')" /seat 2>/dev/null | jq -c '.seat')" \
    '{"config_dir":"/seat","lane":"cc"}'
  rm -f "$RUN_DIR/fleet-lane"
  expect "$lb: pin_lane·가드 1·고정 계정 없는 인벤토리 → PARK lent-seat-unrouted" \
    "$(route__resolve_as 1 "$(tr_req | jq -c '. + {pin_lane: "zz"}')" 2>/dev/null)" \
    '.verdict == "PARK" and .reason == "lent-seat-unrouted" and .account == "zz" and (.recovery | contains("인벤토리에 없다"))'
  export RUN_DIR="$b/run-pin-dormant"
  mkdir -p "$RUN_DIR"
  for g in 0 1; do
    expect "$lb: pin_lane·가드 ${g}·인벤토리 부재 → PARK lent-seat-unrouted, pin_lane 계정" "$(route__resolve_as "$g" "$preq" 2>/dev/null)" \
      "$unr_inv and .account == \"cc\""
  done
  printf 'zz\n' > "$RUN_DIR/fleet-lane"
  expect "$lb: pin_lane·fleet-lane·인벤토리 부재 → PARK lent-seat-unrouted, pin_lane 계정" "$(route__resolve_as 0 "$preq" 2>/dev/null)" \
    "$unr_inv and .account == \"cc\""
  rm -f "$RUN_DIR/fleet-lane"
  printf '{\n' > "$RUN_DIR/inventory.json"
  expect "$lb: pin_lane·가드 0·인벤토리 깨짐 → PARK lent-seat-unrouted, pin_lane 계정" "$(route__resolve_as 0 "$preq" 2>/dev/null)" \
    "$unr_inv and .account == \"cc\""
  rm -f "$RUN_DIR/inventory.json"
  check "$lb: pin_lane 없는 요청·인벤토리 부재 → 휴면 봉투" "$(route__resolve_as 0 "$(tr_req)" 2>/dev/null)" "$(tr_dormant "$(resolve_account)")"
  # 등록 cc 말고 무인 허용이 없는 인벤토리.
  export RUN_DIR="$b/run-noenabled"
  mkdir -p "$RUN_DIR"
  jq -cn --arg h "$HOME" '{schema: "cc-lane-accounts v1", accounts: [{id: "cc", config_dir: ($h + "/.claude-cc"), label: "cc",
    interactive_reserved: true, unattended: "disabled", interactive_lending: "auto", added_at: 0}]}' > "$RUN_DIR/inventory.json"
  expect "$lb: 등록 cc 말고 무인 허용 없음 → PARK no-enabled-account" "$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)" \
    '.verdict == "PARK" and .reason == "no-enabled-account" and (has("account") | not)'

  # 발행 전용 행 고정. 인벤토리에 발행 전용 p 와 대여 등록 cc 가 있고, 둘의 사용량 행은 같은
  # 조직이다. cc 의 대여 결정은 닫혀 있다.
  local now_s pinp
  now_s=$(date -u +%s)
  pinp=$(tr_req | jq -c '. + {kind: "visual-publish", pin_lane: "p"}')
  tr_pub_inv() {
    # tr_pub_inv <파일> [enabled 계정 id…] — 발행 전용 p 와 대여 등록 cc, 그리고 무인 사용 계정들.
    local f="$1"
    shift
    jq -cn --arg h "$HOME" --args '{schema: "cc-lane-accounts v1", accounts: ([
      {id: "cc", config_dir: ($h + "/.claude-cc"), label: "cc", interactive_reserved: true, unattended: "disabled",
       interactive_lending: "auto", added_at: 0},
      {id: "p", config_dir: ($h + "/.claude-p"), label: "p", interactive_reserved: false, unattended: "disabled",
       publish_only: true, added_at: 0}]
      + [$ARGS.positional[] | {id: ., config_dir: ($h + "/.claude-" + .), label: ., interactive_reserved: false,
         unattended: "enabled", added_at: 0}])}' "$@" > "$f"
  }
  tr_pub_usage() {
    # tr_pub_usage <주간 사용률> — 이 절의 상태 루트에 cc·p 의 같은 조직 사용량 행과 a 의 행을 쓴다.
    jq -cn --argjson now "$now_s" --argjson u7 "$1" --arg h "$HOME" '{schema: "cc-lane-usage v1", written_at_epoch: $now,
      publish_interval_s: 300,
      accounts: ([("cc", "p") as $i | {id: $i, config_dir: ($h + "/.claude-" + $i), org_hash: "hc", login: "ok", status: "allowed",
          windows: {five_hour: {utilization: 0.1, resets_at_epoch: ($now + 3600), observed_at_epoch: ($now - 60), source: "tracker"},
                    seven_day: {utilization: $u7, resets_at_epoch: ($now + 86400), observed_at_epoch: ($now - 60), source: "tracker"}}}
          + (if $i == "cc" then {lending: {state: "closed", mode: "auto", evaluated_at_epoch: ($now - 30)}} else {} end)]
        + [{id: "a", config_dir: ($h + "/.claude-a"), org_hash: "ha", login: "ok", status: "allowed",
            windows: {five_hour: {utilization: 0.9, resets_at_epoch: ($now + 3600), observed_at_epoch: ($now - 60), source: "tracker"},
                      seven_day: {utilization: 0.1, resets_at_epoch: ($now + 86400), observed_at_epoch: ($now - 60), source: "tracker"}}}])}' \
      > "$XDG_STATE_HOME/cc-lane/usage.json"
  }
  export XDG_STATE_HOME="$b/pstate"
  mkdir -p "$XDG_STATE_HOME/cc-lane"
  tr_pub_usage 0.5
  # 무인 사용 가드. 무인 사용이 켜진 계정이 없어도 발행 전용 행 고정만 가드를 건너뛴다.
  export RUN_DIR="$b/run-pub-noenabled" RUN_PACE_ROOT="$b/ppace-1"
  mkdir -p "$RUN_DIR"
  tr_pub_inv "$RUN_DIR/inventory.json"
  out=$(route__resolve_as 1 "$pinp" 2>/dev/null)
  expect "$lb: 무인 사용 없는 인벤토리·pin_lane p → 가드를 건너뛰어 GRANT p" "$out" '.verdict == "GRANT" and .account == "p" and .dormant == false'
  pinrec "$out"
  export RUN_PACE_ROOT="$b/ppace-2"
  expect "$lb: 무인 사용 없는 인벤토리·pin_lane cc → PARK no-enabled-account, 고정 계정" \
    "$(route__resolve_as 1 "$(tr_req | jq -c '. + {pin_lane: "cc"}')" 2>/dev/null)" \
    '.verdict == "PARK" and .reason == "no-enabled-account" and .account == "cc" and .why == null'
  expect "$lb: 무인 사용 없는 인벤토리·고정 없음 → PARK no-enabled-account, 계정 칸 없음" "$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)" \
    '.verdict == "PARK" and .reason == "no-enabled-account" and (has("account") | not)'
  # fleet 대여 레인 런 안의 시각 발행. 런의 fleet-lane 은 cc 이고 대여는 닫혀 있다.
  export RUN_DIR="$b/run-pub-fleet" RUN_PACE_ROOT="$b/ppace-3"
  mkdir -p "$RUN_DIR"
  tr_pub_inv "$RUN_DIR/inventory.json" a
  printf 'cc\n' > "$RUN_DIR/fleet-lane"
  out=$(route__resolve_as 1 "$pinp" 2>/dev/null)
  expect "$lb: fleet-lane cc 런·pin_lane p·주간 0.5 → GRANT p" "$out" '.verdict == "GRANT" and .account == "p"'
  pinrec "$out"
  export RUN_PACE_ROOT="$b/ppace-4"
  out=$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)
  expect "$lb: fleet-lane cc 런·pin_lane 없음 → PARK pinned-lend-blocked, 계정 cc" "$out" \
    '.verdict == "PARK" and .reason == "pinned-lend-blocked" and .account == "cc" and .why == "closed"'
  pinrec "$out"
  tr_pub_usage 0.98
  export RUN_PACE_ROOT="$b/ppace-5"
  out=$(route__resolve_as 1 "$pinp" 2>/dev/null)
  expect "$lb: fleet-lane cc 런·pin_lane p·주간 0.98 → PARK pinned-publish-blocked(reserve)" "$out" \
    '.verdict == "PARK" and .reason == "pinned-publish-blocked" and .account == "p" and .why == "reserve"'
  pinrec "$out"
}

tr_guard_sections() {
  local rs="$1" lb="$2" b
  b="$WORK/guard-$lb"
  mkdir -p "$b"
  tr_in_run "$rs" tr_g_cells "$lb" "$b/cells"
  tr_in_run "$rs" tr_g_matrix "$lb" "$b/m0"
  tr_in_run "$rs" tr_g_once "$lb" "$b/once"
  tr_in_run "$rs" tr_g_shipped "$lb" "$b/shipped"
}

tr_guard_sections "$TR_RUN_SH" "원본"
mkdir -p "$WORK/guard-lent"
tr_in_run "$TR_RUN_SH" tr_g_lent "대여 고정" "$WORK/guard-lent"
check "오케스트레이터에 빌드 스위치 이름이 남지 않는다" \
  "$(grep -l -r 'ROUTE_ROUTING_BUILD_COMPLETE' "$TR_ORCH" || true)" ""

# ===========================================================================
# 입력 판독 — 인벤토리 분류기
# ===========================================================================
INV="$WORK/inv"
mkdir -p "$INV"
inv_case() {
  # inv_case <이름> <jq 변형> <기대 rc> [기대 사유]
  local f="$INV/$1.json" rc=0
  jq -cn --arg h "$HOME" '{schema: "cc-lane-accounts v1", accounts: [
      {id: "a", config_dir: ($h + "/.claude-a"), label: "a", interactive_reserved: false, unattended: "enabled", added_at: 0},
      {id: "c", config_dir: ($h + "/.claude-c"), label: "c", interactive_reserved: true, unattended: "disabled", added_at: 0}]}
    | '"$2" > "$f"
  bash "$TR_ROUTE" inventory-check "$f" 2>"$f.err" || rc=$?
  check "인벤토리 $1 → rc $3" "$rc" "$3"
  if [ -n "${4:-}" ]; then
    check "인벤토리 $1 → 사유 $4" "$(grep -c "($4)" "$f.err")" 1
  fi
}
inv_case "유효" '.' 0
inv_case "스키마 불일치" '.schema = "cc-lane-accounts v2"' 1 schema
inv_case "id 중복" '.accounts[1].id = "a"' 1 id-duplicate
inv_case "접두 밖 config_dir" '.accounts[0].config_dir = "/tmp/.claude-a"' 1 config_dir-prefix
inv_case "끝 슬래시" '.accounts[0].config_dir += "/"' 1 config_dir-trailing-slash
inv_case "unattended 값 밖" '.accounts[0].unattended = "on"' 1 unattended
inv_case "interactive_reserved 비불리언" '.accounts[0].interactive_reserved = "no"' 1 interactive_reserved
inv_case "예약인데 disabled 아님" '.accounts[1].unattended = "draining"' 1 reserved-not-disabled
printf '{"schema":' > "$INV/parse.json"
rc=0; bash "$TR_ROUTE" inventory-check "$INV/parse.json" 2>"$INV/parse.err" || rc=$?
check "인벤토리 파싱 불가 → rc 1" "$rc" 1
check "인벤토리 파싱 불가 → 사유 parse" "$(grep -c '(parse)' "$INV/parse.err")" 1
rc=0; bash "$TR_ROUTE" inventory-check "$INV/absent.json" 2>/dev/null || rc=$?
check "인벤토리 부재 → rc 2" "$rc" 2

# 판정 말뭉치. cc-lane 이 같은 바이트의 파일을 갖고 같은 두 칸을 맞춘다. 치명 판정은
# `inventory-check` 의 rc 와 사유로, 연성 판정은 rc 0 그대로 표준 오류 한 줄로 본다.
# 치명 판정이 있는 줄은 연성 줄을 내지 않으므로 그 칸은 `rt_lending_why` 를 직접 부른다.
INVC="$repo_root/tests/fixtures/route-inventory-contract/inventory-verdicts.jsonl"
check "판정 말뭉치는 28줄" "$(grep -c '' "$INVC")" 28
n=0
while IFS= read -r line; do
  n=$((n + 1))
  cn=$(printf '%s' "$line" | jq -r '.case')
  fatal=$(printf '%s' "$line" | jq -r '.fatal')
  soft=$(printf '%s' "$line" | jq -r '.soft')
  f="$INV/corpus-$n.json"
  printf '%s' "$line" | jq -c --arg h "$HOME" '.document | walk(if type == "string" then gsub("@HOME@"; $h) else . end)' > "$f"
  rc=0; bash "$TR_ROUTE" inventory-check "$f" 2>"$f.err" </dev/null || rc=$?
  if [ "$fatal" = ok ]; then
    check "말뭉치 $cn → 치명 rc 0" "$rc" 0
  else
    check "말뭉치 $cn → 치명 rc 1" "$rc" 1
    check "말뭉치 $cn → 치명 사유 $fatal" "$(grep -c "($fatal)" "$f.err")" 1
  fi
  if [ "$fatal" != ok ]; then
    got=$( . "$TR_ROUTE"; jq -r -s "$(route__jq_lib)"' rt_lending_why' "$f" </dev/null 2>/dev/null )
    check "말뭉치 $cn → 연성 판정 $soft(직접)" "$got" "$soft"
  elif [ "$soft" = ok ]; then
    check "말뭉치 $cn → 연성 줄 없음" "$(grep -c '연성 결함' "$f.err")" 0
  else
    check "말뭉치 $cn → 연성 사유 $soft 한 번" "$(grep -c "연성 결함: .*($soft)" "$f.err")" 1
  fi
done < "$INVC"
check "판정 말뭉치의 모든 줄을 돌았다" "$n" 28
out=$(decide '.inventory.accounts = [A("a") + {config_dir: "/h/.claude-a//x/./"}] | ONLY(["a"]) | .inventory.accounts[0].config_dir = "/h/.claude-a//x/." | .usage.accounts = []')
expect "config_dir 는 정규화하지 않고 축자로 싣는다" "$out" '.config_dir == "/h/.claude-a//x/."'

# ===========================================================================
# 입력 판독 — 사용량
# ===========================================================================
USG="$WORK/usage"
mkdir -p "$USG"
usage_file() {
  # usage_file <파일> <jq 변형>
  jq -cn --argjson now "$NOW" '{schema: "cc-lane-usage v1", written_at_epoch: $now, publish_interval_s: 300,
    accounts: [{id: "a", config_dir: "/h/.claude-a", org_hash: "h1", login: "ok", status: "allowed",
      windows: {five_hour: {utilization: 0.1, resets_at_epoch: ($now + 3600), observed_at_epoch: ($now - 60), source: "tracker"},
                seven_day: {utilization: 0.1, resets_at_epoch: ($now + 86400), observed_at_epoch: ($now - 60), source: "tracker"}}}]}
    | '"$2" > "$1"
}
check "사용량 부재" "$(bash "$TR_ROUTE" usage-read "$USG/none.json" "$NOW")" '{"state":"absent"}'
printf 'garbage' > "$USG/garbage.json"
check "사용량 깨짐" "$(bash "$TR_ROUTE" usage-read "$USG/garbage.json" "$NOW")" '{"state":"corrupt"}'
usage_file "$USG/schema.json" '.schema = "cc-lane-usage v9"'
check "사용량 다른 스키마" "$(bash "$TR_ROUTE" usage-read "$USG/schema.json" "$NOW")" '{"state":"corrupt"}'
for kind in absent corrupt; do
  out=$(decide ".usage = {state: \"$kind\"}")
  expect "사용량 $kind 에서도 라우팅은 꺼지지 않는다" "$out" '.verdict == "GRANT" and .basis == "first" and .admitted_as == "unknown"'
done
usage_file "$USG/stale.json" '.written_at_epoch = ($now - 901) | .accounts[0].login = "expired"'
out=$(bash "$TR_ROUTE" usage-read "$USG/stale.json" "$NOW" 2>"$USG/stale.err")
expect "낡은 파일은 창 값을 빼고 식별 필드를 남긴다" "$out" \
  '.fresh == false and (.accounts[0] | has("windows") | not) and .accounts[0].org_hash == "h1" and .accounts[0].config_dir == "/h/.claude-a"'
check "낡은 파일의 비-ok 로그인은 경고한다" "$(grep -c '로그인' "$USG/stale.err")" 1
out=$(decide "ONLY([\"a\"]) | .usage = $out")
expect "낡은 로그인은 ok 로 다룬다" "$out" '.verdict == "GRANT" and .account == "a"'
usage_file "$USG/fresh-3x.json" '.written_at_epoch = ($now - 900)'
expect "3 × 주기 경계는 아직 신선하다" "$(bash "$TR_ROUTE" usage-read "$USG/fresh-3x.json" "$NOW")" '.fresh == true and (.accounts[0] | has("windows"))'
usage_file "$USG/nowritten.json" 'del(.written_at_epoch)'
expect "written_at_epoch 결측은 낡음" "$(bash "$TR_ROUTE" usage-read "$USG/nowritten.json" "$NOW")" '.fresh == false and (.accounts[0] | has("windows") | not)'
out=$(decide '.usage.accounts[0].login = "expired"')
expect "신선한 비-ok 로그인 계정은 후보에서 빠진다" "$out" '.verdict == "GRANT" and .account == "b"'
out=$(classify 'ONLY(["a"]) | USE([UW("a"; W(0.1; $now + 3600) + {observed_at_epoch: ($now - 1801)}; W(0.1; $now + 86400))])')
expect "TTL 을 넘긴 창은 unknown" "$out" '.groups[0].windows.five_hour.state == "unknown" and .accounts[0].class == "U"'
out=$(classify 'ONLY(["a"]) | USE([UW("a"; W(0.1; $now + 3600) + {source: "mystery"}; W(0.1; $now + 86400))])')
expect "모르는 source 의 창은 unknown" "$out" '.groups[0].windows.five_hour.state == "unknown"'
out=$(classify 'ONLY(["a"]) | USE([UW("a"; W(0.9; $now - 10) + {observed_at_epoch: ($now - 9000)}; W(0.1; $now + 86400))])')
expect "now ≥ resets_at 인 창은 낡았어도 reset_elapsed" "$out" '.groups[0].windows.five_hour.state == "reset_elapsed" and .accounts[0].class == "R"'
# 사용량 주소 출처(`oauth-usage`)는 같은 TTL 규칙으로 읽히고, 옛 발행기의 `tracker` 창도 그대로 읽힌다.
OAU='{source: "oauth-usage"}'
out=$(classify "ONLY([\"a\"]) | USE([UW(\"a\"; W(0.1; \$now + 3600) + $OAU + {observed_at_epoch: (\$now - 1800)}; W(0.1; \$now + 86400) + $OAU)])")
expect "oauth-usage 창은 TTL 안이면 known" "$out" '.groups[0].windows.five_hour.state == "known" and .groups[0].windows.seven_day.state == "known"'
out=$(classify "ONLY([\"a\"]) | USE([UW(\"a\"; W(0.1; \$now + 3600) + $OAU + {observed_at_epoch: (\$now - 1801)}; W(0.1; \$now + 86400) + $OAU)])")
expect "oauth-usage 창은 TTL 을 넘기면 unknown" "$out" '.groups[0].windows.five_hour.state == "unknown" and .accounts[0].class == "U"'
out=$(classify "ONLY([\"a\"]) | USE([UW(\"a\"; W(0.9; \$now - 10) + $OAU + {observed_at_epoch: (\$now - 9000)}; W(0.1; \$now + 86400) + $OAU)])")
expect "oauth-usage 창은 now ≥ resets_at 이면 낡았어도 reset_elapsed" "$out" '.groups[0].windows.five_hour.state == "reset_elapsed" and .accounts[0].class == "R"'
out=$(classify 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.1)])')
expect "tracker 창은 그대로 known 으로 읽힌다" "$out" '.groups[0].windows.five_hour.state == "known" and .groups[0].windows.seven_day.state == "known" and .groups[0].windows.five_hour.source == "tracker"'
out=$(classify 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.1) + {exhausted_until_epoch: ($now + 100)}])')
expect "exhausted_until_epoch > now 는 소진" "$out" '.accounts[0].class == "X"'
out=$(classify 'ONLY(["a"]) | USE([UA("a"; 0.1; 1.3)])')
expect "utilization ≥ 1.0 은 소진이고 클램프하지 않는다" "$out" '.groups[0].windows.seven_day.state == "exhausted" and .groups[0].windows.seven_day.u_bp == 13000'
out=$(decide '.usage.accounts[0].config_dir = "/h/.claude-a/"')
expect "같은 id 의 config_dir 불일치는 그 계정만 뺀다" "$out" '.verdict == "GRANT" and .account == "b"'
out=$(classify '.usage.accounts[0].config_dir = "/h/.claude-a/"')
expect "불일치는 그 계정에만 표시된다" "$out" '([.accounts[] | select(.mismatch)] | map(.id)) == ["a"]'

# ===========================================================================
# 입력 판독 — 차용 기록
# ===========================================================================
BRD="$WORK/borrow"
BRO="$WORK/borrow-out"
mkdir -p "$BRD" "$BRO"
bfile() {
  # bfile <파일> <jq 변형> — 유효한 차용 중 기록(기증자 u3)을 변형해 쓴다.
  mkdir -p "${1%/*}"
  jq -cn '{schema: "cc-lane-borrow v1", state: "borrowed", lane_config_dir: "/lane",
    donor: {id: "u3", config_dir: "/h/.claude-u3"}, since_epoch: 1} | '"$2" > "$1"
}
br_read() { ( . "$TR_ROUTE"; route_borrow_read "$@" ); }
br_tree() { find "$BRD" 2>/dev/null | LC_ALL=C sort; }
br_case() {
  # br_case <이름> <파일> <기대 한 줄> — 출력, rc 0, 빈 표준 오류, 트리 무변화를 한 단언으로 본다.
  local before rc=0 out
  before=$(br_tree)
  out=$(br_read "$2" 2>"$BRO/err") || rc=$?
  check "차용 기록 $1" "$rc|$out|$(wc -c < "$BRO/err" | tr -d ' ')|$([ "$(br_tree)" = "$before" ] && printf same || printf changed)" \
    "0|$3|0|same"
}
CORRUPT='{"state":"corrupt"}'
mkdir -p "$BRD/a1"
br_case "부재" "$BRD/a1/cc-lane/borrow.json" '{"state":"absent"}'
bfile "$BRD/none.json" '.state = "none" | .donor = null'
br_case "none" "$BRD/none.json" '{"state":"none"}'
bfile "$BRD/none-d.json" '.state = "none"'
br_case "none 이 기증자를 지명" "$BRD/none-d.json" '{"state":"none"}'
for st in intent borrowed returning; do
  bfile "$BRD/$st.json" ".state = \"$st\""
  br_case "$st" "$BRD/$st.json" "{\"state\":\"$st\",\"lane_config_dir\":\"/lane\",\"donor\":{\"id\":\"u3\",\"config_dir\":\"/h/.claude-u3\"}}"
done
# 공유 차용 표시. `borrowed` 이고 최상위 `share` 가 불리언 참일 때만 판독이 `share: true` 를
# 싣는다. 형이 틀린 값과 다른 상태의 공유는 싣지 않고 손상도 아니다.
bfile "$BRD/share.json" '.share = true'
br_case "borrowed 공유" "$BRD/share.json" '{"state":"borrowed","lane_config_dir":"/lane","donor":{"id":"u3","config_dir":"/h/.claude-u3"},"share":true}'
bfile "$BRD/share-str.json" '.share = "true"'
br_case "borrowed 의 문자열 공유는 싣지 않는다" "$BRD/share-str.json" '{"state":"borrowed","lane_config_dir":"/lane","donor":{"id":"u3","config_dir":"/h/.claude-u3"}}'
bfile "$BRD/share-false.json" '.share = false'
br_case "borrowed 의 거짓 공유는 싣지 않는다" "$BRD/share-false.json" '{"state":"borrowed","lane_config_dir":"/lane","donor":{"id":"u3","config_dir":"/h/.claude-u3"}}'
for st in intent returning; do
  bfile "$BRD/share-$st.json" ".state = \"$st\" | .share = true"
  br_case "$st 의 공유는 싣지 않는다" "$BRD/share-$st.json" "{\"state\":\"$st\",\"lane_config_dir\":\"/lane\",\"donor\":{\"id\":\"u3\",\"config_dir\":\"/h/.claude-u3\"}}"
done
printf '{"schema":' > "$BRD/broken.json"
br_case "깨진 JSON" "$BRD/broken.json" "$CORRUPT"
bfile "$BRD/schema.json" '.schema = "cc-lane-borrow v2"'
br_case "모르는 스키마" "$BRD/schema.json" "$CORRUPT"
: > "$BRD/empty.json"
br_case "빈 파일" "$BRD/empty.json" "$CORRUPT"
bfile "$BRD/one.json" '.'
cat "$BRD/one.json" "$BRD/one.json" > "$BRD/two.json"
br_case "두 문서" "$BRD/two.json" "$CORRUPT"
bfile "$BRD/array.json" '[.]'
br_case "배열" "$BRD/array.json" "$CORRUPT"
bfile "$BRD/nodir.json" '.donor.config_dir = ""'
br_case "빈 donor.config_dir" "$BRD/nodir.json" "$CORRUPT"
bfile "$BRD/nolane.json" '.lane_config_dir = ""'
br_case "빈 lane_config_dir" "$BRD/nolane.json" "$CORRUPT"
mkdir -p "$BRD/isdir.json"
br_case "경로에 디렉터리" "$BRD/isdir.json" "$CORRUPT"
ln -s "$BRD/one.json" "$BRD/link.json"
br_case "유효 파일을 가리키는 심링크" "$BRD/link.json" "$CORRUPT"
ln -s "$BRD/missing.json" "$BRD/dangling.json"
br_case "끊긴 심링크" "$BRD/dangling.json" "$CORRUPT"
br_case "상대 경로 인자" "one.json" "$CORRUPT"
# FIFO 는 열면 막힌다. 판독기를 배경으로 띄워 공용 기다림으로 보고, 상한 안에 끝나지
# 않으면 tr_bg_call 이 끊어 종료 코드가 `상한` 이 되므로 이 단언이 실패한다.
mkfifo "$BRD/fifo.json"
before=$(br_tree)
tr_bg_call "$BRO/fifo.out" "$BRO/fifo.err" br_read "$BRD/fifo.json"
check "차용 기록 FIFO 는 열지 않고 곧바로 손상" \
  "$TR_BG_RC|$(cat "$BRO/fifo.out")|$(wc -c < "$BRO/fifo.err" | tr -d ' ')|$([ "$(br_tree)" = "$before" ] && printf same || printf changed)" \
  "0|$CORRUPT|0|same"
if [ "$(id -u)" = "0" ]; then
  ok "차용 기록 mode 000 파일(root 는 권한을 우회하므로 생략)"
  ok "차용 기록 mode 000 상위(root 는 권한을 우회하므로 생략)"
else
  bfile "$BRD/perm1/borrow.json" '.'
  chmod 000 "$BRD/perm1/borrow.json"
  br_case "mode 000 파일" "$BRD/perm1/borrow.json" "$CORRUPT"
  chmod 644 "$BRD/perm1/borrow.json"
  bfile "$BRD/perm2/cc-lane/borrow.json" '.'
  chmod 000 "$BRD/perm2/cc-lane"
  br_case "mode 000 상위" "$BRD/perm2/cc-lane/borrow.json" "$CORRUPT"
  chmod 755 "$BRD/perm2/cc-lane"
fi

brr() { bash "$TR_ROUTE" borrow-read "$@"; }
check "borrow-read 부재" "$(brr "$BRD/a1/cc-lane/borrow.json")" '{"state":"absent","donor":null}'
check "borrow-read none" "$(brr "$BRD/none.json")" '{"state":"none","donor":null}'
check "borrow-read none 의 기증자는 null" "$(brr "$BRD/none-d.json")" '{"state":"none","donor":null}'
for st in intent borrowed returning; do
  check "borrow-read $st" "$(brr "$BRD/$st.json")" "{\"state\":\"$st\",\"donor\":\"u3\"}"
done
check "borrow-read 손상" "$(brr "$BRD/broken.json")" '{"state":"corrupt","donor":null}'
check "borrow-read 는 정확히 한 줄" "$(brr "$BRD/borrowed.json" | wc -l | tr -d ' ')" 1
bfile "$BRD/tab.json" '.donor.id = "u\t3"'
check "borrow-read 제어 문자는 JSON 이스케이프" "$(brr "$BRD/tab.json")" '{"state":"borrowed","donor":"u\t3"}'
check "borrow-read 기본 경로를 유도할 수 없으면 손상" "$(env XDG_STATE_HOME= HOME= bash "$TR_ROUTE" borrow-read)" '{"state":"corrupt","donor":null}'
bfile "$BRD/xdg/cc-lane/borrow.json" '.'
check "borrow-read 기본 경로는 XDG_STATE_HOME 아래" "$(env XDG_STATE_HOME="$BRD/xdg" bash "$TR_ROUTE" borrow-read)" '{"state":"borrowed","donor":"u3"}'
mkdir -p "$BRO/noarg"
rc=0; out=$(cd "$BRO/noarg" && br_read) || rc=$?
check "판독기 인자 없음 → rc 2, 빈 표준 출력, 만든 것 없음" "$rc|$out|$(ls -A "$BRO/noarg")" "2||"
rc=0; out=$(brr a b 2>"$BRO/usage.err") || rc=$?
check "borrow-read 인자 초과 → rc 2, 사용법은 표준 오류" "$rc|$out|$(grep -c '^usage: route.sh borrow-read' "$BRO/usage.err")" "2||1"

tr_borrow_ctx_case() {
  local b="$WORK/borrow-ctx" cfg req='{"run_id":"r1","lineage":"S1","event":"first","kind":"implement"}'
  export RUN_DIR="$b/run" RUN_PACE_ROOT="$b/pace"
  mkdir -p "$RUN_DIR" "$b/cwd"
  cd "$b/cwd" || return
  tr_write_inv valid "$RUN_DIR/inventory.json"
  bfile "$b/xdg/cc-lane/borrow.json" '.state = "intent"'
  cfg=$(XDG_STATE_HOME="$b/xdg" route_gather_context "$req" /seat)
  expect "문맥 수집: 절대 XDG_STATE_HOME 의 기록과 경로" "$cfg" \
    ".borrow.state == \"intent\" and .borrow.donor.id == \"u3\" and .borrow_path == \"$b/xdg/cc-lane/borrow.json\""
  cfg=$(XDG_STATE_HOME=rel route_gather_context "$req" /seat)
  expect "문맥 수집: 상대 XDG_STATE_HOME → 손상, 경로 null" "$cfg" '.borrow.state == "corrupt" and .borrow_path == null'
  cfg=$(unset XDG_STATE_HOME; HOME='' route_gather_context "$req" /seat)
  expect "문맥 수집: XDG 없음 + 빈 HOME → 손상, 경로 null" "$cfg" '.borrow.state == "corrupt" and .borrow_path == null'
  cfg=$(unset XDG_STATE_HOME; HOME=relhome route_gather_context "$req" /seat)
  expect "문맥 수집: XDG 없음 + 상대 HOME → 손상, 경로 null" "$cfg" '.borrow.state == "corrupt" and .borrow_path == null'
  cfg=$(XDG_STATE_HOME='' HOME="$b/home" route_gather_context "$req" /seat)
  expect "문맥 수집: XDG 빈 값 + 절대 HOME" "$cfg" \
    ".borrow.state == \"absent\" and .borrow_path == \"$b/home/.local/state/cc-lane/borrow.json\""
}
tr_in_run "$TR_RUN_SH" tr_borrow_ctx_case

# ===========================================================================
# 입력 판독 — 로그 프레임
# ===========================================================================
FR="$WORK/frames"
mkdir -p "$FR"
ts_line() { jq -cn --argjson e "$1" '{type: "assistant", timestamp: ($e | todate | sub("Z$"; ".123Z"))}'; }
rl_line() {
  jq -cn --argjson a "$1" --argjson b "$2" --argjson now "$NOW" '{type: "rate_limit_event",
    rate_limit_info: {rateLimitType: "seven_day", utilization: 0.99,
      unifiedWindows: ({} + (if $a == null then {} else {five_hour: {utilization: $a, resetsAt: ($now + 3600)}} end)
                          + (if $b == null then {} else {seven_day: {utilization: $b, resetsAt: ($now + 86400)}} end))}}'
}
{ ts_line $((NOW - 100)); rl_line 0.2 0.3; } > "$FR/f1.json"
out=$(bash "$TR_ROUTE" frames "$FR/f1.json")
expect "프레임은 unifiedWindows 만 읽고 최상위 값을 무시한다" "$out" \
  ".five_hour.u == 0.2 and .seven_day.u == 0.3 and .five_hour.observed_at_epoch == $((NOW - 100))"
{ rl_line 0.2 0.3; ts_line $((NOW - 100)); } > "$FR/f2.json"
check "앞에 타임스탬프가 없는 프레임은 버린다" "$(bash "$TR_ROUTE" frames "$FR/f2.json")" '{"five_hour":null,"seven_day":null}'
{ ts_line $((NOW - 300)); ts_line $((NOW - 200)); rl_line 0.4 null; ts_line $((NOW - 100)); } > "$FR/f3.json"
out=$(bash "$TR_ROUTE" frames "$FR/f3.json")
expect "관측 시각은 직전 타임스탬프 프레임의 것이고 한 창만 실린 프레임은 그 창만 낸다" "$out" \
  ".five_hour.observed_at_epoch == $((NOW - 200)) and .five_hour.u == 0.4 and .seven_day == null"
{ ts_line $((NOW - 300)); rl_line 0.1 0.1; ts_line $((NOW - 200)); rl_line 0.5 null; } > "$FR/f4.json"
out=$(bash "$TR_ROUTE" frames "$FR/f4.json")
expect "창마다 마지막 판독을 남긴다" "$out" \
  ".five_hour.u == 0.5 and .five_hour.observed_at_epoch == $((NOW - 200)) and .seven_day.u == 0.1 and .seven_day.observed_at_epoch == $((NOW - 300))"

tr_frames_read_case() {
  local b="$FR/read" out
  export RUN_DIR="$b/run"
  mkdir -p "$RUN_DIR/log" "$b/t"
  { ts_line $((NOW - 100)); rl_line 0.2 0.3; } > "$RUN_DIR/log/S1.json"
  { ts_line $((NOW - 60)); rl_line 0.25 null; } > "$RUN_DIR/log/S1.retry.json"
  { ts_line $((NOW - 90)); rl_line 0.6 0.7; } > "$RUN_DIR/log/shift-1.json"
  { ts_line $((NOW - 80)); rl_line 0.9 0.9; } > "$RUN_DIR/log/S2.json"
  live_lease "$b/t" r1 S1 a
  live_lease "$b/t" "r1" "shift#1" b
  live_lease "$b/t" r2 S2 c
  out=$(route_frames_read "$b/t" r1)
  expect "프레임은 이 런의 임대 계정에 귀속된다" "$out" '([.[].account] | unique) == ["a", "b"] and length == 5'
  expect "임대 없는 로그는 버린다" "$out" 'all(.[]; all(.windows[]; .u != 0.9))'
  expect "교대 임대 키에서 shift-<n> 로그를 찾는다" "$out" 'any(.[]; .account == "b" and .windows.seven_day.u == 0.7)'
  expect ".retry 로그도 계보에 귀속된다" "$out" 'any(.[]; .account == "a" and .windows.five_hour.u == 0.25)'
}
tr_in_run "$TR_RUN_SH" tr_frames_read_case

# ===========================================================================
# 비용 표본 저장소 — 작성기
# ===========================================================================
CS="$WORK/costs"
mkdir -p "$CS"
init_line() { jq -cn --argjson e "$1" '{type: "system", subtype: "init", claude_code_version: "2.1.300", timestamp: ($e | todate)}'; }
res_line() { jq -cn --argjson d "$1" '{type: "result", subtype: "success", duration_ms: $d, total_cost_usd: 1.5}'; }
{ init_line $((NOW - 600)); ts_line $((NOW - 500)); rl_line 0.1 0.2; ts_line $((NOW - 400)); rl_line 0.2 0.2
  ts_line $((NOW - 300)); rl_line 0.3 0.25; ts_line $((NOW - 100)); res_line 500000; } > "$CS/impl#1.json"
{ ts_line $((NOW - 400)); rl_line 0.1 null; ts_line $((NOW - 100)); res_line 50000; } > "$CS/impl#2.json"
{ ts_line $((NOW - 400)); rl_line 0.1 0.1; ts_line $((NOW - 100)); } > "$CS/noresult.json"
{ rl_line 0.1 0.1; res_line 5000; } > "$CS/nots.json"
cput() { bash "$TR_ROUTE" cost-sample-put "$1" --run-id r1 --lineage "${3:-S4.A}" --kind "${4:-implement}" --account "${5:-u1}" --log "$2"; }
csn() { if [ -f "$1/samples.jsonl" ]; then wc -l < "$1/samples.jsonl" | tr -d ' '; else printf 없음; fi; }
d="$CS/s1"
rc=0; cput "$d" "$CS/impl#1.json" || rc=$?
check "표본 쓰기는 rc 0 이고 없는 디렉터리를 만든다" "$rc:$(csn "$d")" "0:1"
out=$(cat "$d/samples.jsonl")
expect "표본 줄은 창별 첫·끝 판독과 프레임 수를 담는다" "$out" \
  '.windows.five_hour.u0 == 0.1 and .windows.five_hour.u1 == 0.3 and .windows.five_hour.n == 3
   and .windows.seven_day.u0 == 0.2 and .windows.seven_day.u1 == 0.25 and .windows.seven_day.n == 3
   and .windows.five_hour.r0 == .windows.five_hour.r1 and (.windows.five_hour.r0 | type) == "number"'
expect "프레임 관측 시각은 직전 타임스탬프의 것이다" "$out" \
  ".windows.five_hour.t0 == $((NOW - 500)) and .windows.five_hour.t1 == $((NOW - 300))"
expect "구간 시작은 첫 타임스탬프에서 잘리고 끝은 마지막 타임스탬프다" "$out" \
  ".t_start == $((NOW - 600)) and .t_end == $((NOW - 100))"
expect "결과 줄·init 줄의 진단 필드와 키 필드를 담는다" "$out" \
  '.schema == "cc-cmds-cost-sample v1" and .run_id == "r1" and .lineage == "S4.A" and .log == "impl#1.json"
   and .kind == "implement" and .account == "u1" and .duration_ms == 500000 and .usd == 1.5 and .cli == "2.1.300"'
cput "$d" "$CS/impl#1.json"
check "같은 키를 두 번 쓰면 한 줄" "$(csn "$d")" 1
cput "$d" "$CS/impl#2.json"
check "다른 로그는 줄을 더한다" "$(csn "$d")" 2
expect "구간 시작은 끝에서 duration_ms 를 뺀 값이고 프레임 없는 창은 싣지 않는다" "$(sed -n 2p "$d/samples.jsonl")" \
  ".t_start == $((NOW - 150)) and (.windows | keys) == [\"five_hour\"]"
cp "$CS/impl#2.json" "$CS/impl#3.json"
rc=0; cput "$d" "$CS/impl#3.json" 'B:impl#3' || rc=$?
check "게이트 모양 계보와 로그 이름으로도 한 줄이 된다" "$rc:$(csn "$d"):$(jq -sr '[.[] | select(.log == "impl#3.json")][0].lineage' "$d/samples.jsonl")" '0:3:B:impl#3'
d="$CS/s2"
rc=0; cput "$d" "$CS/noresult.json" || rc=$?
check "결과 줄이 없는 로그는 쓰지 않고 rc 0" "$rc:$(csn "$d")" "0:없음"
rc=0; cput "$d" "$CS/nots.json" || rc=$?
check "타임스탬프가 없는 로그는 쓰지 않고 rc 0" "$rc:$(csn "$d")" "0:없음"
rc=0; cput "$d" "$CS/impl#1.json" S4.A generic || rc=$?
check "닫힌 여섯 부류 밖은 쓰지 않고 rc 0 이며 디렉터리도 만들지 않는다" "$rc:$([ -e "$d" ] && printf 있음 || printf 없음)" "0:없음"
rc=0; cput "$d" "$CS/impl#1.json" S4.A implement - || rc=$?
check "계정 - 는 rc 2" "$rc:$(csn "$d")" "2:없음"
rc=0; cput "$d" "$CS/impl#1.json" S4.A implement '(미상)' || rc=$?
check "계정 (미상) 은 rc 2" "$rc:$(csn "$d")" "2:없음"
rc=0; cput "$d" "$CS/missing.json" || rc=$?
check "없는 로그는 rc 2" "$rc" 2
d="$CS/s3"
mkdir -p "$d"
{ printf 'not json\n'
  jq -cn --argjson e "$NOW" '{schema: "cc-cmds-cost-sample v0", run_id: "r0", log: "x.json", t_end: $e}'
  jq -cn --argjson e $((NOW - 15 * 86400)) '{schema: "cc-cmds-cost-sample v1", run_id: "r0", log: "old.json", t_end: $e}'
  jq -cn --argjson e "$NOW" '{schema: "cc-cmds-cost-sample v1", run_id: "r0", log: "keep.json", t_end: $e}'; } > "$d/samples.jsonl"
cput "$d" "$CS/impl#1.json"
check "깨진 줄·다른 스키마·14일 넘은 줄은 쓰기에서 지워진다" "$(jq -sr '[.[].log] | sort | join(",")' "$d/samples.jsonl")" "impl#1.json,keep.json"
d="$CS/s4"
mkdir -p "$d"
jq -cn --argjson now "$NOW" 'range(4005) | {schema: "cc-cmds-cost-sample v1", run_id: "r0", log: "s\(.).json", t_end: ($now - 100000 + .)}' > "$d/samples.jsonl"
cput "$d" "$CS/impl#1.json"
check "t_end 기준 최신 4000줄만 남는다" "$(csn "$d"):$(head -n 1 "$d/samples.jsonl" | jq -r .log):$(tail -n 1 "$d/samples.jsonl" | jq -r .log)" "4000:s6.json:impl#1.json"
d="$CS/s5"
mkdir -p "$d/.lock"
printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$d/.lock/owner"
printf '%s\n' '{"keep":1}' > "$d/samples.jsonl"
rc=0; cput "$d" "$CS/impl#1.json" 2>/dev/null || rc=$?
check "잡힌 락 아래의 쓰기는 표본을 버리고 파일을 건드리지 않는다" "$rc:$(cat "$d/samples.jsonl")" '3:{"keep":1}'

# ===========================================================================
# 입력 판독 — 병합
# ===========================================================================
out=$(classify 'ONLY(["a"]) | USE([UA("a"; 0.5; 0.1) | .windows.five_hour.observed_at_epoch = ($now - 100)])
  | .frames = [{account: "a", observed_at_epoch: ($now - 50), windows: {five_hour: {u: 0.2, resets_at: ($now + 3600)}}}]')
expect "더 신선한 프레임이 이긴다" "$out" '.groups[0].windows.five_hour.u_bp == 2000 and .groups[0].windows.five_hour.source == "stage-log"'
out=$(classify 'ONLY(["a"]) | USE([UA("a"; 0.5; 0.1) | .windows.five_hour.observed_at_epoch = ($now - 100)])
  | .frames = [{account: "a", observed_at_epoch: ($now - 200), windows: {five_hour: {u: 0.2, resets_at: ($now + 3600)}}}]')
expect "더 신선한 사용량 창이 이긴다" "$out" '.groups[0].windows.five_hour.u_bp == 5000'
out=$(classify 'ONLY(["a"]) | USE([UA("a"; 0.5; 0.1) | .windows.five_hour.observed_at_epoch = ($now - 100)])
  | .frames = [{account: "a", observed_at_epoch: ($now - 100), windows: {five_hour: {u: 0.3, resets_at: ($now + 3600)}}}]')
expect "관측 시각이 같으면 큰 쪽이 이긴다" "$out" '.groups[0].windows.five_hour.u_bp == 5000'
out=$(classify 'USE([(UA("a"; 0.5; 0.1) + {org_hash: "h"} | .windows.five_hour.observed_at_epoch = ($now - 100)),
                   (UA("b"; 0.3; 0.1) + {org_hash: "h"} | .windows.five_hour.observed_at_epoch = ($now - 30))])
  | ITEMS([LG("r2"; "S1"; "a"; true), LG("r3"; "S1"; "b"; true)])')
expect "같은 org_hash 는 한 그룹이다" "$out" \
  "(.groups | length) == 1 and .groups[0].group == \"org:h\" and .groups[0].count == 2 and .groups[0].sigma.seven_day == $((2 * TR7))"
expect "그룹 창 값은 구성원 중 가장 신선한 판독" "$out" '.groups[0].windows.five_hour.u_bp == 3000'
out=$(classify '.')
expect "org_hash 없는 계정은 단일 그룹" "$out" '([.groups[].group]) == ["acct:a", "acct:b"]'

# ===========================================================================
# 선택 규칙
# ===========================================================================
MIX='.inventory.accounts = [A("a-u"), A("b-k"), A("c-r"), A("d-x")]
  | USE([UA("b-k"; 0.1; 0.1), UW("c-r"; W(0.9; $now - 10); W(0.05; $now + 86400)), UA("d-x"; 0.1; 1.2)])'
out=$(classify "$MIX")
expect "네 부류가 규칙대로 붙는다" "$out" '[.accounts[] | .class] == ["U", "K", "R", "X"]'
expect "R 이 K·U·X 를 앞선다" "$(decide "$MIX")" '.account == "c-r" and .basis == "first"'
expect "K 가 U 를 앞선다" "$(decide "$MIX | .inventory.accounts |= map(select(.id != \"c-r\"))")" '.account == "b-k"'
expect "U 는 X 를 앞선다" "$(decide "$MIX | .inventory.accounts |= map(select(.id == \"a-u\" or .id == \"d-x\"))")" '.account == "a-u" and .admitted_as == "unknown"'
out=$(decide "$MIX | .inventory.accounts |= map(select(.id == \"d-x\"))")
expect "X 만 남으면 group-exhausted 로 기다린다" "$out" ".verdict == \"WAIT\" and .reason == \"group-exhausted\" and .group == \"acct:d-x\" and .until_epoch == $((NOW + 86400))"
out=$(decide '.inventory.accounts = [A("a-u"), A("z-r")] | USE([UW("z-r"; W(0.9; $now - 10); W(0.6; $now + 86400))])')
expect "reset_elapsed 는 잔여가 적어도 U 아래로 밀리지 않는다" "$out" '.account == "z-r"'

out=$(decide '.inventory.accounts = [A("a"), A("c") + {interactive_reserved: true, unattended: "disabled"}]
  | USE([UA("a"; 0.1; 0.1) + {org_hash: "h"}, UA("c"; 0.1; 0.1) + {org_hash: "h"}])')
expect "interactive_reserved 는 그룹으로 전파된다" "$out" '.verdict == "WAIT"'
out=$(decide '.inventory.accounts = [A("a"), A("c") + {interactive_reserved: true, unattended: "disabled"}]
  | USE([UA("a"; 0.1; 0.1), UA("c"; 0.1; 0.1)])')
expect "다른 그룹의 예약은 막지 않는다" "$out" '.verdict == "GRANT" and .account == "a"'

DRAIN='.inventory.accounts = [A("a") + {unattended: "draining"}] | USE([UA("a"; 0.1; 0.1)])'
expect "draining 은 새 부여에서 빠진다" "$(decide "$DRAIN")" '.verdict == "WAIT"'
expect "draining 은 살아 있는 임대의 유지에 남는다" "$(decide "$DRAIN | REQ({event: \"crash-retry\"}) | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)])")" \
  '.verdict == "GRANT" and .basis == "sticky" and .account == "a"'
expect "draining 은 살아 있는 임대의 재개에 남는다" "$(decide "$DRAIN | REQ({event: \"resume\"}) | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)])")" \
  '.verdict == "GRANT" and .basis == "resume-bound" and .account == "a"'
out=$(decide "$DRAIN | REQ({event: \"resume\", bound_account: \"a\"})")
expect "반납 뒤 draining 계정의 재개는 PARK" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'

ONE='ONLY(["a", "b"]) | USE([UA("a"; 0.1; 0.6), UA("b"; 0.1; 0.1)])'
FULL_A='ITEMS([LG("r2"; "S1"; "a"; true)])'
out=$(decide "$ONE | $FULL_A | .leases.items += [LG(\"r1\"; \"S1\"; \"a\"; true)] | REQ({event: \"resume\"})")
expect "살아 있는 자기 임대의 재개는 입장 없이 같은 임대" "$out" \
  '.verdict == "GRANT" and .basis == "resume-bound" and .account == "a" and .nonce == "n-r1-S1" and .txn.op == "hold"'
out=$(decide "$ONE | REQ({event: \"resume\", bound_account: \"a\"})")
expect "반납된 계보의 재개는 묶인 계정에 새로 입장한다" "$out" '.verdict == "GRANT" and .basis == "resume-bound" and .account == "a" and .txn.op == "write"'
out=$(decide "$ONE | $FULL_A | REQ({event: \"resume\", bound_account: \"a\"})")
expect "묶인 계정에 자리가 없으면 옮기지 않고 기다린다" "$out" \
  '.verdict == "WAIT" and .reason == "resume-bound-no-room" and .account == "a" and .group == "acct:a"'
out=$(decide "$ONE | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; false)]) | REQ({event: \"resume\", bound_account: \"a\"})")
expect "stale 자기 임대의 재개도 새 입장이다" "$out" '.verdict == "GRANT" and .basis == "resume-bound" and .txn.op == "write" and .nonce == null'
out=$(decide "$ONE | REQ({event: \"resume\", bound_account: \"zz\"})")
expect "인벤토리에 없는 묶인 계정 → PARK" "$out" '.verdict == "PARK" and .reason == "resume-bound-unknown-account"'
expect "묶인 계정이 없으면 → PARK" "$(decide "$ONE | REQ({event: \"resume\"})")" '.verdict == "PARK" and .reason == "resume-unbound"'
out=$(decide "$ONE | .usage.accounts[0].login = \"expired\" | REQ({event: \"resume\", bound_account: \"a\"})")
expect "로그인이 끊긴 묶인 계정 → PARK" "$out" '.verdict == "PARK" and .reason == "resume-logged-out"'
expect "살아 있는 자기 임대의 계정 로그인이 끊기면 → PARK" "$(decide "$ONE | .usage.accounts[0].login = \"expired\" | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"resume\"})")" \
  '.verdict == "PARK" and .reason == "resume-logged-out"'
# 고정 없는 재개의 소진 이관. 묶인 계정이 소진이고 입장을 통과하는 다른 무인 계정이 있으면
# 살아 있는 자기 임대 쪽도 반납된 계보 쪽도 그 계정의 새 세션 GRANT 다. 받을 계정이 없거나
# 고정이 걸렸거나 요청에 `no_migrate` 가 있으면 지금의 결과 그대로다.
X7A='.usage.accounts[0].windows.seven_day.utilization = 1.1'
X5A='.usage.accounts[0].windows.five_hour.utilization = 1.1'
LIVEA='ITEMS([LG("r1"; "S1"; "a"; true)]) | REQ({event: "resume"})'
RETA='REQ({event: "resume", bound_account: "a"})'
MIGOK='.verdict == "GRANT" and .basis == "resume-migrated" and .account == "b" and .fresh == true and .migrated == {from: "a", to: "b", why: "resume-bound-exhausted"} and .txn.op == "write"'
WAITA='.verdict == "WAIT" and .reason == "resume-bound-exhausted" and .account == "a" and (has("migrated") | not)'
expect "살아 있는 자기 임대의 계정이 소진이면 다른 계정 b 의 새 세션으로 옮긴다" "$(decide "$ONE | $X7A | $LIVEA")" "$MIGOK"
expect "반납된 계보의 묶인 계정이 소진이면 다른 계정 b 의 새 세션으로 옮긴다" "$(decide "$ONE | $X7A | $RETA")" "$MIGOK"
for side in "$LIVEA" "$RETA"; do
  case "$side" in ITEMS*) lbl="살아 있는 임대" ;; *) lbl="반납된 계보" ;; esac
  expect "이관 대조($lbl): b 도 소진이면 a 로 기다린다" \
    "$(decide "$ONE | $X7A | .usage.accounts[1].windows.seven_day.utilization = 1.1 | $side")" "$WAITA"
  expect "이관 대조($lbl): b 가 무인 사용에서 빠지면 a 로 기다린다" \
    "$(decide "$ONE | $X7A | .inventory.accounts[1].unattended = \"disabled\" | $side")" "$WAITA"
  expect "이관 대조($lbl): b 의 주간 창이 신선하지 않으면 a 로 기다린다" \
    "$(decide "$ONE | $X7A | .usage.accounts[1].windows.seven_day.observed_at_epoch = (\$now - 4000) | $side")" "$WAITA"
  expect "이관 대조($lbl): no_migrate 이면 b 가 받을 수 있어도 a 로 기다린다" \
    "$(decide "$ONE | $X7A | $side | REQ({no_migrate: true})")" "$WAITA"
  expect "이관($lbl): 5시간 창만 소진이어도 옮긴다" \
    "$(decide "$ONE | $X5A | .usage.accounts[0].windows.seven_day.utilization = 0.1 | $side")" "$MIGOK"
  expect "이관($lbl): 후보가 둘이면 7일 창 실효 사용량이 작은 쪽" \
    "$(decide "ONLY([\"a\", \"b\", \"c\"]) | USE([UA(\"a\"; 0.1; 1.1), UA(\"b\"; 0.1; 0.5), UA(\"c\"; 0.1; 0.2)]) | $side")" \
    '.verdict == "GRANT" and .basis == "resume-migrated" and .account == "c" and .migrated.to == "c"'
  expect "이관 대조($lbl): 대여 좌석 고정이면 옮기지 않는다" \
    "$(decide "$ONE | $X7A | .seat.lane = \"a\" | $side")" '(has("migrated") | not) and .basis != "resume-migrated"'
done
expect "이관 대조: a 의 주간 창이 신선하지 않으면 소진으로 읽지 않아 a 의 resume-bound" \
  "$(decide "$ONE | $X7A | .usage.accounts[0].windows.seven_day.observed_at_epoch = (\$now - 4000) | $LIVEA")" \
  '.verdict == "GRANT" and .basis == "resume-bound" and .account == "a" and (has("migrated") | not)'

out=$(decide "$ONE | $FULL_A | .leases.items += [LG(\"r1\"; \"S1\"; \"a\"; true)] | REQ({event: \"crash-retry\"})")
expect "살아 있는 자기 임대의 crash-retry 는 입장 없이 sticky" "$out" '.verdict == "GRANT" and .basis == "sticky" and .account == "a" and .nonce == "n-r1-S1" and .txn.op == "hold"'
out=$(decide "$ONE | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"hollow-retry\"})")
expect "hollow-retry 도 유지 부류" "$out" '.basis == "sticky" and .account == "a"'
out=$(decide "$ONE | .usage.accounts[0].windows.seven_day.utilization = 1.1 | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"crash-retry\"})")
expect "유지 부적격이면 reassigned-no-room 으로 옮긴다" "$out" '.verdict == "GRANT" and .basis == "reassigned-no-room" and .account == "b" and .txn.op == "write"'
out=$(decide "$ONE | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; false)]) | REQ({event: \"crash-retry\"})")
expect "stale 자기 임대의 재시도는 같은 계정 재입장이 첫 선호" "$out" '.basis == "sticky" and .account == "a" and .txn.op == "write"'
out=$(decide "$ONE | $FULL_A | .leases.items += [LG(\"r1\"; \"S1\"; \"a\"; false)] | REQ({event: \"crash-retry\"})")
expect "stale 자기 임대 계정에 자리가 없으면 reassigned-no-room" "$out" '.basis == "reassigned-no-room" and .account == "b"'
LIM='USE([UA("a"; 0.1; 0.1), UA("b"; 0.2; 0.2)])'
out=$(decide "$LIM | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"limit-reclaim\"})")
expect "한도 회수는 직전 계정을 뺀다" "$out" '.verdict == "GRANT" and .basis == "reassigned-after-limit" and .account == "b"'
out=$(decide "$LIM | REQ({event: \"first-reject\", bound_account: \"a\"})")
expect "첫 요청 거부도 직전 계정을 뺀다" "$out" '.basis == "reassigned-after-limit" and .account == "b"'
out=$(decide "$LIM | ONLY([\"a\"]) | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"limit-reclaim\"})")
expect "직전 계정뿐이면 기다린다" "$out" '.verdict == "WAIT" and .reason == "no-room"'
expect "after_wait 이면 근거 after-wait" "$(decide 'REQ({after_wait: true})')" '.verdict == "GRANT" and .basis == "after-wait"'
expect "sticky 계정이 동률을 깬다" "$(decide 'USE([UA("a"; 0.1; 0.1), UA("b"; 0.1; 0.1)]) | .sticky = ["b"]')" '.account == "b"'

NOROOM='USE([UW("a"; W(0.1; $now + 3600); W(0.95; $now + 5000)), UW("b"; W(0.1; $now + 3600); W(0.95; $now + 3000))])'
out=$(decide "$NOROOM")
expect "후보가 없으면 최소 ready_at 의 그룹으로 기다린다" "$out" \
  ".verdict == \"WAIT\" and .reason == \"no-room\" and .group == \"acct:b\" and .until_epoch == $((NOW + 3000)) and .account == null"
UCC='USE([]) | ITEMS([LG("r2"; "S1"; "a"; true), LG("r3"; "S1"; "b"; true)])'
out=$(decide "$UCC")
expect "미지 동시로만 막히면 until 없이 기다린다" "$out" '.verdict == "WAIT" and .reason == "unknown-concurrency" and .until_epoch == null and .group == "acct:a"'
out=$(decide "$NOROOM | REQ({kind: \"shift\", lineage: \"shift#1\"})")
expect "교대는 기다리지 않고 좌석으로 떨어진다" "$out" '.verdict == "GRANT" and .basis == "shift-seat-fallback" and .config_dir == "/seat" and .account == null and .txn.op == "none"'
out=$(decide "REQ({kind: \"shift\", lineage: \"shift#1\"}) | .leases = {state: \"corrupt\", items: [], corrupt: [{path: \"/t/x.lease\", key: \"r9+x\", why: \"schema\"}], stale_corrupt: []}")
expect "깨진 임대 표에서도 교대는 좌석 폴백" "$out" '.basis == "shift-seat-fallback"'
out=$(decide '.inventory = {state: "absent", accounts: []}')
expect "라우팅 꺼짐은 좌석 single-seat" "$out" '.verdict == "GRANT" and .basis == "single-seat" and .config_dir == "/seat" and .dormant == false'
out=$(decide '.inventory = {state: "corrupt", accounts: []} | REQ({kind: "shift", lineage: "shift#1"})')
expect "깨진 인벤토리는 교대에도 PARK" "$out" '.verdict == "PARK" and .reason == "inventory-corrupt"'

out=$(decide "$NOROOM | .deadline = {deadline_epoch: ($NOW + 3100), expected_duration_s: 200}")
expect "until + 기대 소요 > 마감 → PARK deadline" "$out" ".verdict == \"PARK\" and .reason == \"deadline\" and .ready_at == $((NOW + 3000))"
out=$(decide "$NOROOM | .deadline = {deadline_epoch: ($NOW + 3300), expected_duration_s: 200}")
expect "마감 안이면 기다린다" "$out" '.verdict == "WAIT"'
out=$(decide "$UCC | .deadline = {deadline_epoch: ($NOW + 1), expected_duration_s: 200}")
expect "until 이 없으면 마감이 있어도 기다린다" "$out" '.verdict == "WAIT" and .until_epoch == null'
out=$(decide "$ONE | $FULL_A | REQ({event: \"resume\", bound_account: \"a\"}) | .deadline = {deadline_epoch: ($NOW + 100), expected_duration_s: 200}")
expect "재개 대기도 마감을 넘기면 PARK deadline" "$out" '.verdict == "PARK" and .reason == "deadline"'

# 섞인 후보의 사유 — 지명된 그룹의 후보 항목이 모두 소진일 때만 group-exhausted 다.
# 소진 계정(XU)은 계정 수준 소진 시각을 싣고, 자리 없음 계정은 5시간 0.9(RU)나 주간
# 0.99(KU)로 입장에 실패한다. 같은 org 의 두 계정은 한 그룹이고, 그룹 창은 관측이 더
# 신선한 계정의 것이다.
MIXD='def WO($u; $r; $o): {utilization: $u, resets_at_epoch: $r, observed_at_epoch: ($now + $o), source: "tracker"};
  def PX: {reset_passes: {held: [{id: "rp-x", kind: "seven_day", expires_at_epoch: ($now + 864000)}]}};
  def XU($id; $org; $ready; $o): UW($id; WO(0.2; $now + 3600; $o); WO(1.0; $ready; $o)) + {org_hash: $org, exhausted_until_epoch: $ready};
  def RU($id; $org; $r5): UW($id; WO(0.9; $r5; -60); WO(0.1; $now + 86400; -60)) + {org_hash: $org};
  def KU($id; $org): UW($id; WO(0.2; $now + 3600; -60); WO(0.99; $now + 432000; -60)) + {org_hash: $org};
  def MDL: .deadline = {deadline_epoch: ($now + 3000), expected_duration_s: 600};'
out=$(decide "$MIXD ONLY([\"x\",\"y\"]) | USE([XU(\"x\"; \"aa\"; \$now + 3000; -60), RU(\"y\"; \"bb\"; \$now + 9000)])")
expect "섞인 후보: 소진 그룹이 먼저 준비되면 group-exhausted" "$out" \
  ".verdict == \"WAIT\" and .reason == \"group-exhausted\" and .group == \"org:aa\" and .until_epoch == $((NOW + 3000))"
out=$(decide "$MIXD ONLY([\"x\",\"y\"]) | USE([XU(\"x\"; \"aa\"; \$now + 432000; -60), RU(\"y\"; \"bb\"; \$now + 3600)])")
expect "섞인 후보: 자리 없음 그룹이 먼저 준비되면 no-room" "$out" \
  ".verdict == \"WAIT\" and .reason == \"no-room\" and .group == \"org:bb\" and .until_epoch == $((NOW + 3600))"
out=$(decide "$MIXD ONLY([\"x\",\"y\"]) | USE([XU(\"x\"; \"aa\"; \$now + 432000; -60) + PX, RU(\"y\"; \"bb\"; \$now + 3600)]) | MDL")
expect "섞인 후보: 리셋권으로 지명된 소진 그룹의 예비 공급은 group-exhausted" "$out" \
  '.verdict == "WAIT" and .reason == "group-exhausted" and .group == "org:aa" and .until_epoch == null and .account == null and .reserve.pass_id == "rp-x"'
for ids in x:y y:x; do
  xi=${ids%%:*} ki=${ids#*:}
  out=$(decide "$MIXD ONLY([\"$xi\",\"$ki\"]) | USE([XU(\"$xi\"; \"aa\"; \$now + 432000; -600) + PX, KU(\"$ki\"; \"aa\")]) | MDL")
  expect "섞인 후보: 한 그룹 안 소진 ${xi}·자리 없음 $ki 의 예비 공급은 no-room" "$out" \
    '.verdict == "WAIT" and .reason == "no-room" and .group == "org:aa" and .until_epoch == null and .reserve.pass_id == "rp-x"'
  out=$(decide "$MIXD ONLY([\"$xi\",\"$ki\"]) | USE([XU(\"$xi\"; \"aa\"; \$now + 1800; -600), KU(\"$ki\"; \"aa\")])")
  expect "섞인 후보: 한 그룹 안 소진 ${xi}·자리 없음 $ki 의 시각 대기는 no-room" "$out" \
    ".verdict == \"WAIT\" and .reason == \"no-room\" and .group == \"org:aa\" and .until_epoch == $((NOW + 1800))"
done
out=$(decide "$MIXD ONLY([\"x\",\"y\"]) | USE([XU(\"x\"; \"aa\"; \$now + 3000; -60), XU(\"y\"; \"aa\"; \$now + 5000; -60)])")
expect "섞인 후보: 한 그룹 전부 소진이면 group-exhausted" "$out" \
  ".verdict == \"WAIT\" and .reason == \"group-exhausted\" and .group == \"org:aa\" and .until_epoch == $((NOW + 3000))"
out=$(decide "$MIXD ONLY([\"u\",\"x\"]) | USE([UW(\"u\"; null; null) + {org_hash: \"cc\"},
  UW(\"x\"; null; null) + {org_hash: \"cc\", exhausted_until_epoch: (\$now + 3000)}]) | ITEMS([LG(\"r2\"; \"S1\"; \"u\"; true)])")
expect "섞인 후보: 한 그룹 안 미상 동시성·소진 혼합은 no-room" "$out" \
  ".verdict == \"WAIT\" and .reason == \"no-room\" and .group == \"org:cc\" and .until_epoch == $((NOW + 3000))"
out=$(decide "$MIXD ONLY([\"u\",\"z\"]) | USE([UW(\"u\"; null; null), UW(\"z\"; WO(0.9; null; -60); WO(0.1; \$now + 86400; -60))])
  | ITEMS([LG(\"r2\"; \"S1\"; \"u\"; true)])")
expect "섞인 후보: 시각 없는 대기가 미상 동시성만의 그룹을 지명해도 no-room" "$out" \
  '.verdict == "WAIT" and .reason == "no-room" and .group == "acct:u" and .until_epoch == null'

FIFO='ONLY(["a"]) | USE([UA("a"; 0.1; 0.1)])'
out=$(decide "$FIFO | ITEMS([LR(\"r2\"; \"S7\"; \"a\"; \"wait\"; null; true; 1)])")
expect "종류 없는 옛 대기자가 앞서 있으면 신참은 여유와 상관없이 fifo-yield" "$out" '.verdict == "WAIT" and .reason == "fifo-yield" and .group == "acct:a"'
out=$(decide "$FIFO | ITEMS([LR(\"r1\"; \"S1\"; \"a\"; \"wait\"; null; true; 1), LR(\"r2\"; \"S7\"; \"a\"; \"wait\"; null; true; 2)])")
expect "맨 앞 대기자는 입장한다" "$out" '.verdict == "GRANT" and .account == "a" and .txn.record.seq == 3'
out=$(decide "$FIFO | ITEMS([LR(\"r2\"; \"S7\"; \"a\"; \"wait\"; null; false; 1)])")
expect "죽은 대기자는 막지 않는다" "$out" '.verdict == "GRANT"'

# 여유를 보는 양보. 종류를 실은 앞선 대기자의 몫은 그 종류의 예약(implement 는 5시간
# TR5, 주간 TR7)으로 셈해 그룹 σ 에 얹는다. 사용률 0.1 이면 1000 + TR5 + TR5 가 한도
# 안이라 신참이 들어가고, 5시간 0.5 이면 자기 몫(5000 + TR5)은 담아도 둘은 못 담는다.
KW='def WK($run; $lin; $acct; $live; $seq; $k): LR($run; $lin; $acct; "wait"; null; $live; $seq) + {stage_kind: $k};'
out=$(decide "$KW $FIFO | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"implement\")])")
expect "여유 양보: 종류 실은 앞선 대기자와 신참을 여유가 함께 담으면 신참은 GRANT" "$out" \
  '.verdict == "GRANT" and .account == "a" and .txn.record.seq == 2'
out=$(decide "$KW $FIFO | USE([UA(\"a\"; 0.5; 0.1)]) | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"implement\")])")
expect "여유 양보: 여유가 신참 몫만 담고 앞 순번 몫까지는 못 담으면 fifo-yield" "$out" \
  '.verdict == "WAIT" and .reason == "fifo-yield" and .group == "acct:a" and .until_epoch == null and .cost == null'
expect "여유 양보: 앞선 대기자가 없으면 같은 사용률에서 신참은 GRANT" "$(decide "$FIFO | USE([UA(\"a\"; 0.5; 0.1)])")" \
  '.verdict == "GRANT" and .account == "a"'
out=$(decide "$KW $FIFO | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"implement\"), LR(\"r3\"; \"S8\"; \"a\"; \"wait\"; null; true; 2)])")
expect "여유 양보: 앞선 대기자 가운데 하나라도 종류가 없으면 fifo-yield" "$out" '.verdict == "WAIT" and .reason == "fifo-yield"'
out=$(decide "$KW $FIFO | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"\")])")
expect "여유 양보: 종류가 빈 문자열인 앞선 대기자는 종류 없음으로 읽어 fifo-yield" "$out" '.verdict == "WAIT" and .reason == "fifo-yield"'
out=$(decide "$KW $FIFO | ITEMS([WK(\"r1\"; \"S1\"; \"a\"; true; 2; \"implement\"), WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"implement\")])")
expect "여유 양보: 자기 항목(seq 2)이 있는 대기자도 종류 실은 seq 1 과 함께 담기면 GRANT" "$out" \
  '.verdict == "GRANT" and .account == "a"'
out=$(decide "$KW $FIFO | USE([UA(\"a\"; 0.5; 0.1)]) | ITEMS([WK(\"r1\"; \"S1\"; \"a\"; true; 2; \"implement\"), WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"implement\")])")
expect "여유 양보: 자기 항목(seq 2)이 있어도 seq 1 몫을 못 담으면 fifo-yield" "$out" '.verdict == "WAIT" and .reason == "fifo-yield"'
out=$(decide "$KW $FIFO | USE([UA(\"a\"; 0.5; 0.1)]) | ITEMS([WK(\"r1\"; \"S1\"; \"a\"; true; 1; \"implement\"), WK(\"r2\"; \"S7\"; \"a\"; true; 2; \"implement\")])")
expect "여유 양보: 뒤 순번 항목은 셈에 들지 않는다" "$out" '.verdict == "GRANT" and .account == "a"'
out=$(decide "$KW $FIFO | USE([UA(\"a\"; 0.5; 0.1)]) | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; false; 1; \"implement\")])")
expect "여유 양보: 죽은 항목은 셈에 들지 않는다" "$out" '.verdict == "GRANT" and .account == "a"'
out=$(decide "$KW $FIFO | .config.k.review = {five_hour: 0, seven_day: 0} | USE([UA(\"a\"; 0.5; 0.1)]) | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"review\")])")
expect "여유 양보: 앞선 대기자의 몫은 신참이 아니라 그 대기자의 종류로 센다" "$out" '.verdict == "GRANT" and .account == "a"'
out=$(decide "$KW $FIFO | .config.k.review = \"bad\" | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"review\")])")
expect "여유 양보: 앞선 대기자의 몫을 셀 수 없으면 fifo-yield" "$out" '.verdict == "WAIT" and .reason == "fifo-yield"'

# 봉투의 비용. 입장 판정이 정한 봉투는 그 판정의 창별 비용을 싣고, 판정 없이 정한
# 봉투는 null 이다. PARK·좌석·휴면 봉투에는 키가 없다.
TCOST="{\"five_hour\":{\"bp\":$TC5_BP,\"source\":\"default\"},\"seven_day\":{\"bp\":$TC7_BP,\"source\":\"default\"}}"
expect "새 GRANT 는 두 창 비용을 싣는다" "$(decide '.')" ".verdict == \"GRANT\" and .cost == $TCOST"
out=$(decide "$ONE | $FULL_A | REQ({event: \"resume\", bound_account: \"a\"})")
expect "묶인 계정의 자리 없음 대기는 그 판정의 비용" "$out" ".reason == \"resume-bound-no-room\" and .cost == $TCOST"
out=$(decide "$ONE | .usage.accounts[0].windows.seven_day.utilization = 1.1 | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"resume\"})")
expect "살아 있는 묶인 임대의 소진 이관은 받을 계정 입장 판정의 비용" "$out" \
  ".verdict == \"GRANT\" and .basis == \"resume-migrated\" and .account == \"b\" and .fresh == true and .migrated == {from: \"a\", to: \"b\", why: \"resume-bound-exhausted\"} and .txn.op == \"write\" and .cost == $TCOST"
out=$(decide "$ONE | .usage.accounts[0].windows.seven_day.utilization = 1.1 | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"resume\", no_migrate: true})")
expect "살아 있는 묶인 임대의 소진 대기도 그 판정의 비용" "$out" ".reason == \"resume-bound-exhausted\" and .cost == $TCOST"
out=$(decide "$NOROOM")
expect "빈자리 없음 대기는 고른 후보의 비용" "$out" ".reason == \"no-room\" and .cost == $TCOST"
out=$(decide "$LIM | ONLY([\"a\"]) | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"limit-reclaim\"})")
expect "until 이 없는 빈자리 없음 대기는 null" "$out" '.reason == "no-room" and .until_epoch == null and has("cost") and .cost == null'
out=$(decide "$FIFO | ITEMS([LR(\"r2\"; \"S7\"; \"a\"; \"wait\"; null; true; 1)])")
expect "FIFO 양보 대기(종류 없는 옛 대기자 앞)는 null" "$out" '.reason == "fifo-yield" and has("cost") and .cost == null'
out=$(decide "$UCC")
expect "미지 동시성 대기는 null" "$out" '.reason == "unknown-concurrency" and has("cost") and .cost == null'
out=$(decide "$ONE | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"crash-retry\"})")
expect "기존 임대의 재GRANT 는 null" "$out" '.basis == "sticky" and .txn.op == "hold" and has("cost") and .cost == null'
out=$(decide "$ONE | REQ({event: \"resume\"})")
expect "PARK 봉투에는 비용 키가 없다" "$out" '.verdict == "PARK" and (has("cost") | not)'
expect "좌석 봉투에는 비용 키가 없다" "$(decide '.inventory = {state: "absent", accounts: []}')" '.basis == "single-seat" and (has("cost") | not)'

# 차용 기록. 문맥의 borrow 를 직접 지정한다.
for ev in first crash-retry resume shift classify; do
  run=decide
  case "$ev" in
    first) f='.' ;;
    crash-retry) f='ITEMS([LG("r1"; "S1"; "a"; true)]) | REQ({event: "crash-retry"})' ;;
    resume) f='ITEMS([LG("r1"; "S1"; "a"; true)]) | REQ({event: "resume"})' ;;
    shift) f="$NOROOM | REQ({kind: \"shift\", lineage: \"shift#1\"})" ;;
    classify) f='.'; run=classify ;;
  esac
  want=$($run "$f")
  check "차용 기록 부재·none 의 $ev 출력은 키 없는 출력과 바이트가 같다" \
    "$($run "$f | .borrow = {state: \"absent\"}")
$($run "$f | .borrow = {state: \"none\"}")" "$want
$want"
done
check "none 이 기증자를 지명해도 기록 부재와 바이트가 같다" \
  "$(decide '.borrow = {state: "none", donor: {id: "a", config_dir: "/h/.claude-a"}}')" "$(decide '.')"
expect "차용 중 기증자는 풀에서 빠진다" "$(decide 'LEND("a")')" '.verdict == "GRANT" and .account == "b"'
BGRP='.inventory.accounts = [A("a"), A("b"), A("c")]
  | USE([UA("a"; 0.2; 0.2) + {org_hash: "h"}, UA("b"; 0.3; 0.3), UA("c"; 0.1; 0.1) + {org_hash: "h"}])'
expect "차용이 없으면 그룹 h 가 먼저다" "$(decide "$BGRP")" '.account == "a"'
expect "기증자와 그룹을 공유하는 계정도 풀에서 빠지고 다른 그룹은 남는다" "$(decide "$BGRP | LEND(\"a\")")" '.verdict == "GRANT" and .account == "b"'
expect "분류는 기증자와 그룹 동료를 표시한다" "$(classify "$BGRP | LEND(\"a\")")" '[.accounts[] | .borrowed // null] == ["donor", null, "group"]'
out=$(decide "$BGRP | LEND(\"a\") | ITEMS([LG(\"r1\"; \"S1\"; \"c\"; false)]) | REQ({event: \"crash-retry\"})")
expect "그룹 동료 위 재시도 재진입도 빠진다" "$out" '.verdict == "GRANT" and .basis == "reassigned-no-room" and .account == "b"'
expect "기증자는 id 만 일치해도 기증자" "$(decide '.borrow = BRW("borrowed"; "a"; "/elsewhere")')" '.account == "b"'
expect "기증자는 config_dir 만 일치해도 기증자" "$(decide '.borrow = BRW("borrowed"; "zz"; "/h/.claude-a")')" '.account == "b"'
expect "끝 슬래시가 붙은 기증자 디렉터리는 일치가 아니다" "$(decide '.borrow = BRW("borrowed"; "zz"; "/h/.claude-a/")')" '.account == "a"'
for acct in a c; do
  for f in 'REQ({nonce: "n-r1-S1"})' 'REQ({event: "crash-retry"})' 'REQ({event: "resume"})'; do
    g="$BGRP | ITEMS([LG(\"r1\"; \"S1\"; \"$acct\"; true)]) | $f"
    out=$(decide "$g | LEND(\"a\")")
    check "차용 중 $acct 위의 이어 가기 $f 는 기록 부재와 같다" "$out" "$(decide "$g")"
    seen "$out"
  done
done
out=$(decide "$BGRP | LEND(\"a\") | REQ({event: \"resume\", bound_account: \"c\"})")
expect "그룹 동료의 비생존 바인딩 재개 → WAIT resume-bound-borrowed" "$out" \
  '.verdict == "WAIT" and .reason == "resume-bound-borrowed" and .group == "org:h" and .account == "c" and .until_epoch == null and .cost == null'
out=$(decide "$BGRP | LEND(\"a\") | REQ({event: \"resume\", bound_account: \"a\"})")
expect "차용 기증자에 묶인 재개 → 기증자 그룹을 지명한 WAIT resume-bound-borrowed" "$out" \
  '.verdict == "WAIT" and .reason == "resume-bound-borrowed" and .group == "org:h" and .account == "a" and .until_epoch == null and .cost == null'
expect "차용 중 재개 대기는 임대를 쓰지 않는다" "$out" '.txn == null or .txn.op == "none"'
out=$(decide "$DRAIN | LEND(\"a\") | REQ({event: \"resume\", bound_account: \"a\"})")
expect "차용 기증자라도 draining 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide '.inventory.accounts = [A("a"), A("c") + {interactive_reserved: true, unattended: "disabled"}]
  | USE([UA("a"; 0.1; 0.1) + {org_hash: "h"}, UA("c"; 0.1; 0.1) + {org_hash: "h"}]) | LEND("a") | REQ({event: "resume", bound_account: "a"})')
expect "차용 기증자라도 예약 그룹 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BGRP | .usage.accounts[0].config_dir = \"/elsewhere\" | LEND(\"a\") | REQ({event: \"resume\", bound_account: \"a\"})")
expect "차용 기증자라도 디렉터리 불일치 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BGRP | .usage.accounts[0].login = \"expired\" | LEND(\"a\") | REQ({event: \"resume\", bound_account: \"a\"})")
expect "차용 기증자에 묶인 계정의 로그인이 끊기면 지금처럼 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BGRP | LEND(\"a\") | .leases = {state: \"corrupt\", items: [], corrupt: [{path: \"/t/x.lease\", key: \"r9+x\", why: \"schema\"}], stale_corrupt: []} | REQ({event: \"resume\", bound_account: \"a\"})")
expect "차용 기증자에 묶인 재개라도 임대 표가 깨지면 지금처럼 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BGRP | .borrow = BRW(\"corrupt\"; \"a\"; \"/h/.claude-a\") | REQ({event: \"resume\", bound_account: \"a\"})")
expect "차용 기록이 깨지면 기증자를 지명해도 묶인 재개 → PARK borrow-record-corrupt" "$out" '.verdict == "PARK" and .reason == "borrow-record-corrupt"'
# 실제 차용 상태. 레인 행 cc 가 기증자 a 의 조직에 들어와 그룹이 차용 때문에만 예약된다.
BREAL='.inventory.accounts = [A("a"), A("b"), A("c"), A("cc") + {interactive_reserved: true, unattended: "disabled"}]
  | USE([UA("a"; 0.2; 0.2) + {org_hash: "h"}, UA("b"; 0.3; 0.3), UA("c"; 0.1; 0.1) + {org_hash: "h"}, UA("cc"; 0.2; 0.2) + {org_hash: "h"}])
  | .borrow = (BRW("borrowed"; "a"; "/h/.claude-a") | .lane_config_dir = "/h/.claude-cc")'
BREAL_A="REQ({event: \"resume\", bound_account: \"a\"})"
expect "레인 행이 기증자 조직에 들어온 차용: 기증자의 보기는 예약 그룹이면서 차용 예약이다" "$(classify "$BREAL")" \
  '.accounts[] | select(.id == "a") | .group_reserved == true and .reserved_by_borrow == true and .borrowed == "donor"'
for acct in a c; do
  out=$(decide "$BREAL | REQ({event: \"resume\", bound_account: \"$acct\"})")
  expect "레인 행이 기증자 조직에 들어온 차용: $acct 에 묶인 재개 → 기증자 그룹을 지명한 WAIT resume-bound-borrowed" "$out" \
    ".verdict == \"WAIT\" and .reason == \"resume-bound-borrowed\" and .group == \"org:h\" and .account == \"$acct\" and .until_epoch == null and .cost == null"
  expect "레인 행이 기증자 조직에 들어온 차용: $acct 의 재개 대기는 임대를 쓰지 않는다" "$out" '.txn == null or .txn.op == "none"'
done
for st in intent returning; do
  out=$(decide "$BREAL | .borrow.state = \"$st\" | $BREAL_A")
  expect "레인 행이 기증자 조직에 있는 차용 상태 $st: 기증자에 묶인 재개 → WAIT resume-bound-borrowed" "$out" \
    '.verdict == "WAIT" and .reason == "resume-bound-borrowed" and .group == "org:h" and .account == "a"'
done
out=$(decide "$BREAL | .inventory.accounts += [A(\"d\") + {interactive_reserved: true, unattended: \"disabled\"}]
  | .usage.accounts += [UA(\"d\"; 0.1; 0.1) + {org_hash: \"h\"}] | $BREAL_A")
expect "차용 중이라도 같은 조직에 레인 아닌 예약 행이 있으면 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BREAL | .borrow.state = \"none\" | $BREAL_A")
expect "차용이 없으면 레인 행과 같은 조직인 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BREAL | .inventory.accounts[0].unattended = \"draining\" | $BREAL_A")
expect "레인 행이 들어온 차용이라도 draining 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BREAL | .usage.accounts[0].config_dir = \"/elsewhere\" | $BREAL_A")
expect "레인 행이 들어온 차용이라도 디렉터리 불일치 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BREAL | .usage.accounts[0].login = \"expired\" | $BREAL_A")
expect "레인 행이 들어온 차용이라도 로그인이 끊긴 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BREAL | .leases = {state: \"corrupt\", items: [], corrupt: [{path: \"/t/x.lease\", key: \"r9+x\", why: \"schema\"}], stale_corrupt: []} | $BREAL_A")
expect "레인 행이 들어온 차용이라도 임대 표가 깨지면 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
out=$(decide "$BREAL | .borrow.state = \"corrupt\" | $BREAL_A")
expect "차용 기록이 깨지면 레인 행과 같은 조직인 계정의 재개는 PARK resume-bound-ineligible" "$out" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
expect "레인 행이 들어온 차용 중 새 기동은 기증자 그룹을 빼고 고른다" "$(decide "$BREAL")" '.verdict == "GRANT" and .account == "b"'
BC='.borrow = {state: "corrupt"}'
expect "손상 차용 기록: 풀 → PARK borrow-record-corrupt" "$(decide "$BC")" '.verdict == "PARK" and .reason == "borrow-record-corrupt"'
out=$(decide "$BC | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; false)]) | REQ({event: \"crash-retry\"})")
expect "손상 차용 기록: 재시도 재진입 → PARK" "$out" '.verdict == "PARK" and .reason == "borrow-record-corrupt"'
out=$(decide "$BC | REQ({event: \"resume\", bound_account: \"a\"})")
expect "손상 차용 기록: 바인딩 재개 → PARK" "$out" '.verdict == "PARK" and .reason == "borrow-record-corrupt"'
for f in 'REQ({nonce: "n-r1-S1"})' '.' 'REQ({event: "crash-retry"})' 'REQ({event: "resume"})'; do
  out=$(decide "$BC | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | $f")
  expect "손상 차용 기록에서도 살아 있는 자기 임대의 이어 가기 $f 는 진행" "$out" '.verdict == "GRANT" and .account == "a" and .nonce == "n-r1-S1"'
done
out=$(decide "$BC | REQ({kind: \"shift\", lineage: \"shift#1\"})")
expect "손상 차용 기록의 교대는 손상 표시 좌석" "$out" '.basis == "shift-seat-fallback" and .borrow == {state: "corrupt", donor: null}'
out=$(decide "$BC | .leases = {state: \"corrupt\", items: [], corrupt: [{path: \"/t/x.lease\", key: \"r9+x\", why: \"schema\"}], stale_corrupt: []}")
expect "손상 차용 기록과 깨진 표가 겹치면 lease-table-corrupt" "$out" '.verdict == "PARK" and .reason == "lease-table-corrupt"'
SEAT='.inventory = {state: "absent", accounts: []}'
out=$(decide "$SEAT | .borrow = BRW(\"borrowed\"; \"u3\"; \"/h/.claude-u3\")")
expect "좌석 == lane 이면 single-seat 봉투 끝에 borrow" "$out" \
  '.basis == "single-seat" and .borrow == {state: "borrowed", donor: "u3"} and (keys_unsorted | map(select(. != "txn")) | last) == "borrow"'
check "좌석 == lane + / 이면 표시하지 않는다" "$(decide "$SEAT | .borrow = (BRW(\"borrowed\"; \"u3\"; \"/h/.claude-u3\") | .lane_config_dir = \"/seat/\")")" "$(decide "$SEAT")"
check "좌석 ≠ lane 이면 표시하지 않는다" "$(decide "$SEAT | .borrow = (BRW(\"borrowed\"; \"u3\"; \"/h/.claude-u3\") | .lane_config_dir = \"/other\")")" "$(decide "$SEAT")"
expect "손상 기록의 좌석 표시" "$(decide "$SEAT | $BC")" '.basis == "single-seat" and .borrow == {state: "corrupt", donor: null}'

# ===========================================================================
# 예약 산술
# ===========================================================================
B7=$((10000 - TK7 * TC7_BP))
expect "합이 정확히 10000 이면 입장" "$(admit1 "ONLY([\"a\"]) | USE([UB(\"a\"; 1000; $B7)])")" '.admitted == true and .admitted_as == "known"'
expect "1 bp 넘으면 거부" "$(admit1 "ONLY([\"a\"]) | USE([UB(\"a\"; 1000; $((B7 + 1)))])")" '.admitted == false and .failed == ["seven_day"]'
S7=1000
B7S=$((10000 - S7 - TK7 * TC7_BP))
SIG="ITEMS([LR(\"r2\"; \"S1\"; \"a\"; \"grant\"; {five_hour: 0, seven_day: $S7}; true; 1)])"
expect "Σ 를 포함한 경계에서 입장" "$(admit1 "ONLY([\"a\"]) | USE([UB(\"a\"; 1000; $B7S)]) | $SIG")" '.admitted == true'
expect "Σ 를 포함한 경계 + 1 bp 에서 거부" "$(admit1 "ONLY([\"a\"]) | USE([UB(\"a\"; 1000; $((B7S + 1)))]) | $SIG")" '.admitted == false'
B5=$((10000 - TK5 * TC5_BP))
SWAPCTX="ONLY([\"a\"]) | USE([UB(\"a\"; $B5; 1000)]) | .config.cap_bp = 10000"
expect "창마다의 k 로 입장" "$(admit1 "$SWAPCTX")" '.admitted == true'
out=$(admit1 "$SWAPCTX | .config.k.default = {five_hour: $TK7, seven_day: $TK5}")
expect "두 창의 k 를 바꾸면 판정이 바뀐다" "$out" '.admitted == false and (.failed | index("five_hour") != null)'
expect "저장되는 예약은 k·c" "$(admit1 "$SWAPCTX")" ".reservation_bp == {five_hour: $TR5, seven_day: $TR7}"

CAPC=".config.c.five_hour.default = 0.01 | .config.cap_bp = $TCAP | ONLY([\"a\"])"
expect "5시간 0.7999 는 상한 아래" "$(admit1 "$CAPC | USE([UA(\"a\"; 0.7999; 0.1)])")" '.admitted == true'
expect "5시간 0.80 은 상한에서 거부" "$(admit1 "$CAPC | USE([UA(\"a\"; 0.80; 0.1)])")" '.admitted == false and .failed == ["cap"]'
expect "5시간 0.8001 은 거부" "$(admit1 "$CAPC | USE([UA(\"a\"; 0.8001; 0.1)])")" '.admitted == false and .failed == ["cap"]'
check "0.57 은 곱해 내리면 경계를 놓치는 표본이다" "$(jq -n '0.57 * 10000 | floor')" 5699
expect "0.57 표본은 반올림으로 상한 5700 에서 거부" "$(admit1 ".config.c.five_hour.default = 0.01 | .config.cap_bp = 5700 | ONLY([\"a\"]) | USE([UA(\"a\"; 0.57; 0.1)])")" \
  '.admitted == false and .failed == ["cap"]'
expect "reset_elapsed 5시간 창은 상한을 통과한다" "$(admit1 "$CAPC | USE([UW(\"a\"; W(0.95; \$now - 10); W(0.1; \$now + 86400))])")" '.admitted == true'
out=$(decide "$CAPC | USE([UA(\"a\"; 0.9; 0.1)]) | ITEMS([LG(\"r1\"; \"S1\"; \"a\"; true)]) | REQ({event: \"crash-retry\"})")
expect "상한은 살아 있는 임대의 유지에 걸리지 않는다" "$out" '.verdict == "GRANT" and .basis == "sticky"'
rc=0; ctx 'del(.config.cap_bp)' | bash "$TR_ROUTE" decide >/dev/null 2>&1 || rc=$?
check "cap_bp 가 없으면 rc 2" "$rc" 2

expect "c 는 default 로 떨어진다" "$(admit1 'ONLY(["a"])')" ".reservation_bp.seven_day == $((TK7 * TC7_BP))"
expect "c 는 by_kind 가 default 를 이긴다" "$(admit1 'ONLY(["a"]) | .config.c.seven_day.by_kind.implement = 0.05')" ".reservation_bp.seven_day == $((TK7 * 500))"
expect "c 는 by_group 이 by_kind 를 이긴다" "$(admit1 'ONLY(["a"]) | .config.c.seven_day.by_kind.implement = 0.05 | .config.c.seven_day.by_group["acct:a"].implement = 0.1')" \
  ".reservation_bp.seven_day == $((TK7 * 1000)) and .cost.seven_day == {bp: 1000, source: \"group-kind\"}"
expect "그룹 칸은 부류를 가린다" "$(admit1 'ONLY(["a"]) | .config.c.seven_day.by_kind.implement = 0.05 | .config.c.seven_day.by_group["acct:a"].review = 0.1')" \
  ".reservation_bp.seven_day == $((TK7 * 500)) and .cost.seven_day == {bp: 500, source: \"kind\"}"
expect "입장 결과는 창마다 비용과 출처를 싣는다" "$(admit1 'ONLY(["a"])')" \
  ".cost == {five_hour: {bp: $TC5_BP, source: \"default\"}, seven_day: {bp: $TC7_BP, source: \"default\"}}"

# ===========================================================================
# 비용 표 — 표본에서 칸 값으로
# ===========================================================================
# 티켓 문맥: 계정 u4 하나(5시간 0.25, 주간 0.82), 같은 계정 위 다른 런의 살아 있는
# 부여(5시간 4600, 주간 <다른7>). 배수는 출하 상수에 기대지 않고 5시간 1·주간 2 를
# 넣는다. 표본은 서로 겹치지 않게 1000초 간격으로 둔다(분모 1).
CT_JQ='
def CCFG: {max_age_s: 604800, max_n: 40, min_n: 3, floor: {five_hour: 0.01, seven_day: 0.005}, hygiene: {min_frames: 3, min_cover: 0.5}};
def WIN($u0; $d; $te; $len): {u0: $u0, u1: ($u0 + $d), r0: ($now + 3600), r1: ($now + 3600), n: 5, t0: ($te - $len), t1: $te};
def SMP($acct; $kind; $i; $d5; $d7):
  ($now - 1000 * ($i + 1)) as $te
  | {schema: "cc-cmds-cost-sample v1", run_id: "rs", lineage: ("l" + ($i | tostring)), log: ("\($acct)-\($kind)-\($i).json"),
     kind: $kind, account: $acct, t_start: ($te - 100), t_end: $te, duration_ms: 100000, usd: 1, cli: "x",
     windows: ({} + (if $d5 == null then {} else {five_hour: WIN(0.1; $d5; $te; 100)} end)
                  + (if $d7 == null then {} else {seven_day: WIN(0.5; $d7; $te; 100)} end))};
def S3($acct; $kind; $d5; $d7): [range(0; 3) | SMP($acct; $kind; .; $d5; $d7)];
def COSTS($xs): .config.cost = CCFG | .cost_samples = ([$xs[] | tojson] | join("\n"));
def TICKET($o7): ONLY(["u4"]) | USE([UA("u4"; 0.25; 0.82)])
  | ITEMS([LR("r0"; "B:x#1"; "u4"; "grant"; {five_hour: 4600, seven_day: $o7}; true; 1)])
  | REQ({run_id: "r1", lineage: "B:impl#3", event: "first", kind: "implement"})
  | .config.k.default = {five_hour: 1, seven_day: 2} | .config.cap_bp = 8000
  | .config.c.five_hour.default = 0.15 | .config.c.seven_day.default = 0.02;
'
cadmit() { admit1 "$CT_JQ $1" u4; }
ctable() { ctx "$CT_JQ $1" | bash "$TR_ROUTE" cost-table; }

# 1. 입장 짝.
out=$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0.01))')
expect "실측 칸(주간 0.01)이면 티켓 사례가 입장한다" "$out" \
  '.admitted == true and .cost.seven_day == {bp: 100, source: "group-kind"} and .reservation_bp.seven_day == 200'
out=$(cadmit 'TICKET(1600)')
expect "표본이 없고 기본값이면 주간만 거부한다" "$out" \
  '.admitted == false and .failed == ["seven_day"] and .cost.five_hour.source == "default" and .cost.seven_day.source == "default"'
# 2. `>` 고정.
expect "실측 칸에서도 다른 주간 1601 이면 거부" "$(cadmit 'TICKET(1601) | COSTS(S3("u4"; "implement"; 0.01; 0.01))')" \
  '.admitted == false and .failed == ["seven_day"]'
# 3. 반올림 고정.
expect "중앙값 0.01004 는 입장" "$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0.01004))')" \
  '.admitted == true and .reservation_bp.seven_day == 200'
expect "중앙값 0.01005 는 거부" "$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0.01005))')" \
  '.admitted == false and .reservation_bp.seven_day == 202'
check "0.82 - 0.81 은 0.01 아래의 부동소수 잡음이다" "$(jq -n '(0.82 - 0.81) < 0.01')" true
out=$(cadmit 'TICKET(1600) | COSTS([range(0; 3) | SMP("u4"; "implement"; .; 0.01; 0.01) | .windows.seven_day.u0 = 0.81 | .windows.seven_day.u1 = 0.82])')
expect "빼기의 잡음 표본도 200 으로 입장" "$out" '.admitted == true and .reservation_bp.seven_day == 200'
# 4. 바닥값.
out=$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0))')
expect "모두 0 인 주간 표본은 바닥값 0.005 로 입장하고 출처는 칸 그대로" "$out" \
  '.admitted == true and .reservation_bp.seven_day == 100 and .cost.seven_day == {bp: 50, source: "group-kind"}'
expect "주간 바닥값 0.0101 이면 거부" "$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0)) | .config.cost.floor.seven_day = 0.0101')" \
  '.admitted == false and .failed == ["seven_day"]'
# 5. 5시간.
expect "5시간 표본(0.01)이면 입장" "$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0.01)) | .config.c.five_hour.default = 0.46')" \
  '.admitted == true and .cost.five_hour == {bp: 100, source: "group-kind"}'
expect "5시간 표본 없이 0.46 이면 5시간 거부" "$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; null; 0.01)) | .config.c.five_hour.default = 0.46')" \
  '.admitted == false and .failed == ["five_hour"] and .cost.five_hour.source == "default"'
# 6. 내려감.
expect "주간 0.04 칸은 800 bp 예약" "$(cadmit 'TICKET(0) | COSTS(S3("u4"; "implement"; 0.01; 0.04))')" '.reservation_bp.seven_day == 800'
out=$(cadmit 'TICKET(0) | COSTS([range(0; 3) | SMP("u4"; "implement"; .; 0.01; 0.04) | .t_end -= 8 * 86400 | .t_start -= 8 * 86400]
                                + S3("u4"; "implement"; 0.01; 0.02))')
expect "7일을 넘긴 0.04 가 빠지고 0.02 가 들어오면 400 bp" "$out" '.reservation_bp.seven_day == 400'
out=$(cadmit 'TICKET(0) | COSTS([range(0; 3) | SMP("u4"; "implement"; .; 0.01; 0.04) | .t_end -= 8 * 86400 | .t_start -= 8 * 86400])')
expect "7일을 넘긴 높은 표본만 남은 칸은 기본값으로 내려간다" "$out" '.cost.seven_day.source == "default"'
OLD20='[range(20; 40) | SMP("u4"; "implement"; .; 0.01; 0.04)] + [range(0; 20) | SMP("u4"; "implement"; .; 0.01; 0.02)]'
expect "0.04 스물·0.02 스물이면 중앙값 0.03" "$(cadmit "TICKET(0) | COSTS($OLD20)")" '.cost.seven_day.bp == 300'
expect "41번째 표본이 가장 오래된 것을 밀어낸다" \
  "$(cadmit "TICKET(0) | COSTS($OLD20 + [SMP(\"u4\"; \"implement\"; -1; 0.01; 0.02)])")" '.cost.seven_day.bp == 200'
# 7. 출처 순서.
out=$(cadmit 'TICKET(0) | COSTS([range(0; 2) | SMP("u4"; "implement"; .; 0.01; 0.03)] + [range(2; 4) | SMP("zz"; "implement"; .; 0.01; 0.03)])')
expect "그룹 칸이 3개 미만이면 부류 칸" "$out" '.cost.seven_day == {bp: 300, source: "kind"}'
out=$(cadmit 'TICKET(0) | COSTS([range(0; 2) | SMP("u4"; "implement"; .; 0.01; 0.03)])')
expect "부류 칸도 3개 미만이면 기본값" "$out" '.cost.seven_day == {bp: 200, source: "default"}'
out=$(cadmit 'TICKET(0) | COSTS(S3("u4"; "review"; 0.01; 0.03))')
expect "다른 부류 표본의 값은 새지 않는다" "$out" '.cost.seven_day == {bp: 200, source: "default"}'
# 8. 귀속.
OVL='def OV($i; $d7): SMP("u4"; "implement"; $i; 0.01; $d7) | .t_end = ($now - 500) | .t_start = ($now - 600)
       | .windows.seven_day.t0 = .t_start | .windows.seven_day.t1 = .t_end;'
out=$(ctable "$OVL TICKET(0) | COSTS([OV(0; 0.02), OV(1; 0.02), SMP(\"u4\"; \"implement\"; 5; 0.01; 0.01)])")
expect "구간이 완전히 겹친 두 표본은 각각 증가분의 절반" "$out" \
  ".seven_day.by_group[\"acct:u4\"].implement | (.value * 10000 | round) == 100 and .n == 3 and .oldest == $((NOW - 6000))"
out=$(ctable "$OVL TICKET(0) | COSTS([OV(0; 0.02), OV(1; 0.02), SMP(\"u4\"; \"implement\"; 5; 0.01; 0.01), (OV(2; 0.02) | .account = \"zz\")])")
expect "다른 그룹 표본은 나누지 않는다" "$out" \
  '(.seven_day.by_group["acct:u4"].implement.value * 10000 | round) == 100 and .seven_day.by_group["acct:zz"] == null'
out=$(ctable "$OVL TICKET(0) | COSTS([OV(0; 0.03), OV(1; 0.03), (OV(2; 0.03) | .windows.seven_day.n = 2), SMP(\"u4\"; \"implement\"; 5; 0.01; 0.01)])")
expect "위생에서 걸러진 표본도 분모에 든다" "$out" '.seven_day.by_group["acct:u4"].implement | (.value * 10000 | round) == 100 and .n == 3'
# 9. 위생.
HYG='def H($i; f): SMP("u4"; "implement"; $i; 0.01; 0.02) | f;'
out=$(ctable "$HYG TICKET(0) | COSTS(S3(\"u4\"; \"implement\"; 0.01; 0.01)
  + [H(10; .windows.seven_day.n = 2), H(11; .windows.seven_day.t0 = (.t_end - 40)),
     H(12; .windows.seven_day.r1 += 1), H(13; .windows.seven_day.u1 = 0.49)])")
expect "프레임 2개·덮는 비율 0.4·리셋 변경·감소 표본은 빠진다" "$out" '.seven_day.by_group["acct:u4"].implement | .n == 3 and (.value * 10000 | round) == 100'
out=$(ctable "$HYG TICKET(0) | COSTS([H(10; .windows.seven_day.n = 3), H(11; .windows.seven_day.t0 = (.t_end - 50)),
  H(12; .windows.seven_day.u1 = .windows.seven_day.u0)])")
expect "프레임 3개·덮는 비율 0.5·증가 0 표본은 든다" "$out" '.seven_day.by_group["acct:u4"].implement | .n == 3 and (.value * 10000 | round) == 200'
out=$(cadmit "$HYG TICKET(0) | COSTS(S3(\"u4\"; \"implement\"; 0.01; 0.01) + [H(10; .t_start = .t_end | .windows.seven_day.t0 = .t_end)])")
expect "구간 길이 0 표본은 오류 없이 빠진다" "$out" '.cost.seven_day == {bp: 100, source: "group-kind"}'
# 10. 판독 검증.
out=$(ctable 'TICKET(0) | COSTS(S3("u4"; "implement"; 0.01; 0.01)) | .cost_samples += "\nnot json\n" + ({schema: "cc-cmds-cost-sample v0"} | tojson)')
expect "깨진 줄·다른 스키마는 판독에서 빠진다" "$out" '.seven_day.by_kind.implement.n == 3'
out=$(ctable 'TICKET(0) | COSTS(S3("u4"; "implement"; 0.01; 0.01) + [SMP("-"; "implement"; 7; 0.01; 0.09), SMP("(미상)"; "implement"; 8; 0.01; 0.09),
  SMP("u4"; "generic"; 9; 0.01; 0.09), (SMP("u4"; "implement"; 10; 0.01; 0.09) | .t_end = ($now + 400)),
  (SMP("u4"; "implement"; 11; 0.01; 0.09) | .windows.seven_day.u1 = 1.5), (SMP("u4"; "implement"; 12; 0.01; 0.09) | .windows.seven_day.n = 2.5)])')
expect "계정·부류·시각·창 값이 어긋난 줄은 판독에서 빠진다" "$out" '.seven_day.by_kind.implement | .n == 3 and (.value * 10000 | round) == 100'
out=$(ctable 'TICKET(0) | COSTS(S3("u4"; "implement"; 0.01; 0.05) + [SMP("u4"; "implement"; 0; 0.01; 0.01), SMP("u4"; "implement"; 1; 0.01; 0.01)])')
expect "같은 키가 둘이면 뒤의 것을 쓴다" "$out" '.seven_day.by_kind.implement | .n == 3 and (.value * 10000 | round) == 100'
# 12. 설정이 없거나 숫자가 아니면 빈 표.
for f in 'del(.config.cost)' '.config.cost.max_n = "40"' '.config.cost.floor.seven_day = null'; do
  out=$(cadmit "TICKET(1600) | COSTS(S3(\"u4\"; \"implement\"; 0.01; 0.01)) | $f")
  expect "설정 결함($f)은 오류 없이 모든 출처 default" "$out" '.cost.five_hour.source == "default" and .cost.seven_day.source == "default"'
done
# 13. cost-table.
out=$(ctable 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0.01))')
expect "cost-table 은 그룹·부류 칸과 부류 칸의 값·표본 수·가장 오래된 t_end 를 낸다" "$out" \
  "[.seven_day.by_group[\"acct:u4\"].implement, .five_hour.by_kind.implement]
   | all(.[]; (.value * 10000 | round) == 100 and .n == 3 and .oldest == $((NOW - 3000)))"
CT_ADM=$(cadmit 'TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0.01))')
check "cost-table 의 칸 값은 admit 의 비용과 같다" \
  "$(printf '%s' "$out" | jq -c '[.five_hour, .seven_day] | map(.by_group["acct:u4"].implement.value * 10000 | round)')" \
  "$(printf '%s' "$CT_ADM" | jq -c '[.cost.five_hour.bp, .cost.seven_day.bp]')"
TR_EMPTY_PACE="$WORK/ct-pace"
mkdir -p "$TR_EMPTY_PACE"
ctx "$CT_JQ"' TICKET(1600) | COSTS(S3("u4"; "implement"; 0.01; 0.01))' | RUN_PACE_ROOT="$TR_EMPTY_PACE" bash "$TR_ROUTE" cost-table >/dev/null
check "cost-table 은 costs/ 를 만들지 않는다" "$( [ -e "$TR_EMPTY_PACE/costs" ] && printf yes || printf no)" "no"
expect "표본이 없으면 빈 표" "$(ctable 'TICKET(1600)')" \
  '. == {five_hour: {by_kind: {}, by_group: {}}, seven_day: {by_kind: {}, by_group: {}}}'

UNK='ONLY(["a"]) | USE([])'
expect "미지 그룹의 첫 입장은 unknown 이고 예약을 싣는다" "$(admit1 "$UNK")" \
  ".admitted == true and .admitted_as == \"unknown\" and .reservation_bp == {five_hour: $TR5, seven_day: $TR7}"
expect "미지 그룹에 살아 있는 부여가 있으면 거부" "$(admit1 "$UNK | ITEMS([LG(\"r2\"; \"S1\"; \"a\"; true)])")" '.admitted == false and .failed == ["unknown-concurrency"]'
expect "미지 그룹에 예약 없는 대기자가 있어도 거부" "$(admit1 "$UNK | ITEMS([LR(\"r2\"; \"S1\"; \"a\"; \"wait\"; null; true; 1)])")" '.admitted == false'
out=$(admit1 "$UNK | ITEMS([LR(\"r2\"; \"S1\"; \"a\"; \"future\"; {five_hour: 1, seven_day: 1}; true; 1)])")
expect "예약 있는 모르는 kind 는 미지 상한에 센다" "$out" '.admitted == false'
expect "예약 없는 모르는 kind 는 무시한다" "$(admit1 "$UNK | ITEMS([LR(\"r2\"; \"S1\"; \"a\"; \"future\"; null; true; 1)])")" '.admitted == true'
expect "죽은 항목은 미지 상한에 세지 않는다" "$(admit1 "$UNK | ITEMS([LG(\"r2\"; \"S1\"; \"a\"; false)])")" '.admitted == true'

RST='ONLY(["a"]) | USE([UW("a"; W(0.9; $now - 10); W(0.9; $now - 10))])'
out=$(classify "$RST | ITEMS([LR(\"r2\"; \"S1\"; \"a\"; \"grant\"; {five_hour: 5000, seven_day: 5000}; true; 1)])")
expect "리셋이 지나도 저장된 예약은 Σ 에 남는다" "$out" '.groups[0].sigma == {five_hour: 5000, seven_day: 5000}'
out=$(classify "$RST | ITEMS([LR(\"r2\"; \"S1\"; \"a\"; \"grant\"; {five_hour: 5000, seven_day: 5000}; false; 1)])")
expect "보유자가 모두 죽은 예약은 Σ 에서 빠진다" "$out" '.groups[0].sigma == {five_hour: 0, seven_day: 0}'

tr_consts_case() {
  local cfg want
  cfg=$(route__config_json "$((RUN_PACE_SESSION_WINDOW_PCT_MAX * 100))")
  for pair in K_FIVE_HOUR:.k.default.five_hour K_SEVEN_DAY:.k.default.seven_day K_SHIFT:.k.shift.seven_day \
              C_FIVE_HOUR:.c.five_hour.default C_SEVEN_DAY:.c.seven_day.default \
              TTL_STAGE_LOG_S:'.ttl_s["stage-log"]' TTL_TRACKER_S:.ttl_s.tracker TTL_OAUTH_USAGE_S:'.ttl_s["oauth-usage"]' FILE_STALE_FACTOR:.file_stale_factor \
              COST_MAX_AGE_S:.cost.max_age_s COST_MAX_N:.cost.max_n COST_MIN_N:.cost.min_n \
              COST_FLOOR_FIVE_HOUR:.cost.floor.five_hour COST_FLOOR_SEVEN_DAY:.cost.floor.seven_day \
              COST_HYG_MIN_FRAMES:.cost.hygiene.min_frames COST_HYG_MIN_COVER:.cost.hygiene.min_cover \
              REST_MIN_MASS:.rest_min_mass AFFINITY_TTL_S:.affinity.ttl_s AFFINITY_HOLD_PCT:.affinity.hold_pct \
              ASK_RESUME_N:.ask.resume_n; do
    want=$(sed -n "s/^  \*) readonly ROUTE_${pair%%:*}=\(.*\) ;;\$/\1/p" "$TR_ROUTE")
    check "config 가 상수 ROUTE_${pair%%:*} 를 그대로 옮긴다" "$(printf '%s' "$cfg" | jq -r "${pair#*:}")" "$want"
  done
  # 문맥에 실리지 않는 셋은 짝지을 경로가 없어 소싱한 셸의 값을 직접 본다.
  check "판독 상한 ROUTE_COST_READ_MAX_BYTES" "$ROUTE_COST_READ_MAX_BYTES" 8388608
  check "보존 나이 ROUTE_COST_KEEP_S" "$ROUTE_COST_KEEP_S" 1209600
  check "보존 줄 수 ROUTE_COST_KEEP_LINES" "$ROUTE_COST_KEEP_LINES" 4000
  check "관측 로그 스키마 ROUTE_OBSERVE_SCHEMA" "$ROUTE_OBSERVE_SCHEMA" "cc-cmds-route-observe v1"
  check "관측 로그 정리 문턱 ROUTE_OBSERVE_MAX_BYTES" "$ROUTE_OBSERVE_MAX_BYTES" 16777216
  check "관측 로그 보존 나이 ROUTE_OBSERVE_KEEP_S" "$ROUTE_OBSERVE_KEEP_S" 10368000
  check "단계 기록 스키마 ROUTE_PHASE_SCHEMA" "$ROUTE_PHASE_SCHEMA" "cc-lane-phase v1"
  check "직전 계정 기록 스키마 ROUTE_AFFINITY_SCHEMA" "$ROUTE_AFFINITY_SCHEMA" "cc-cmds-route-affinity v1"
  check "부여 기록 스키마 ROUTE_PICK_SCHEMA" "$ROUTE_PICK_SCHEMA" "cc-cmds-route-pick v1"
  check "config 는 판독 상한과 보존 상수를 싣지 않는다" \
    "$(printf '%s' "$cfg" | jq -c '.cost | keys')" '["floor","hygiene","max_age_s","max_n","min_n"]'
  want=$(sed -n 's/^readonly RUN_PACE_SESSION_WINDOW_PCT_MAX=\([0-9]*\).*$/\1/p' "$TR_RUN_SH")
  export RUN_DIR="$WORK/consts/run" RUN_PACE_ROOT="$WORK/consts/pace"
  mkdir -p "$RUN_DIR"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  cfg=$(route_gather_context '{"run_id":"r1","lineage":"S1","event":"first","kind":"implement"}' "$HOME/.claude")
  check "gather 의 cap_bp 는 run.sh 상한 × 100" "$(printf '%s' "$cfg" | jq -r '.config.cap_bp')" "$((want * 100))"
  check "gather 는 좌석을 인자로 받는다" "$(printf '%s' "$cfg" | jq -r '.seat.config_dir')" "$HOME/.claude"
  check "gather 는 표를 만들지 않는다(costs/ 포함)" "$([ -e "$RUN_PACE_ROOT" ] && printf 있음 || printf 없음)" "없음"
  check "저장소가 없으면 표본 원문은 빈 문자열" "$(printf '%s' "$cfg" | jq -r '.cost_samples == ""')" "true"
  check "단계 기록이 없으면 gather 의 phase 는 absent" "$(printf '%s' "$cfg" | jq -c '.phase')" \
    '{"state":"absent","phase":null,"until_epoch":null,"burst_length_s":null}'
}
tr_in_run "$TR_RUN_SH" tr_consts_case

# 저장소 판독. 표본은 인자가 아니라 파일로 jq 에 넘어가므로 `ARG_MAX` 를 넘는
# 저장소도 문맥에 그대로 실린다. 읽을 수 없거나 상한을 넘는 저장소는 경고하고
# 표본 없이 판정한다 — 수집은 rc 0 이다.
tr_cost_gather_case() {
  local cfg rc f req='{"run_id":"r1","lineage":"S1","event":"first","kind":"implement"}'
  export RUN_DIR="$WORK/cg/run" RUN_PACE_ROOT="$WORK/cg/pace"
  mkdir -p "$RUN_DIR" "$RUN_PACE_ROOT/costs"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  f="$RUN_PACE_ROOT/costs/samples.jsonl"
  jq -nc --argjson now "$NOW" '
    (range(0; 3) as $i | ($now - 1000 * ($i + 1)) as $te
     | {schema: "cc-cmds-cost-sample v1", run_id: "rg", lineage: "l\($i)", log: "g\($i).json", kind: "implement",
        account: "a", t_start: ($te - 100), t_end: $te, duration_ms: 100000, usd: 1, cli: "x",
        windows: {seven_day: {u0: 0.5, u1: 0.53, r0: ($now + 9999), r1: ($now + 9999), n: 5, t0: ($te - 100), t1: $te}}}),
    (range(0; 30000) | {schema: "padding", pad: "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"})' > "$f"
  rc=0
  cfg=$(route_gather_context "$req" /seat) || rc=$?
  # 기준은 고정값이다. `getconf ARG_MAX` 는 Linux 에서 스택 한도의 1/4 이라
  # 러너마다 이 픽스처보다 클 수 있다. 2097152 는 macOS 의 ARG_MAX 와 Linux 의
  # 단일 인자 상한 131072 를 모두 넘으므로, 표본이 인자로 넘어가면 어느 호스트에서나
  # 수집이 실패한다.
  check "인자 상한을 넘는 저장소로도 수집은 rc 0" "$rc/$( [ "$(wc -c < "$f")" -gt 2097152 ] && printf big || printf small)" "0/big"
  check "그 표본 원문의 길이가 파일 크기와 같다" \
    "$(printf '%s' "$cfg" | jq -r '.cost_samples | length')" "$(wc -c < "$f" | tr -d '[:space:]')"
  check "그 표본이 판정의 비용 표에 쓰인다" \
    "$(printf '%s' "$cfg" | bash "$TR_ROUTE" cost-table | jq -r '.seven_day.by_kind.implement.value * 10000 | round')" "300"
  head -c 9000000 /dev/zero > "$f"
  rc=0
  cfg=$(route_gather_context "$req" /seat 2>"$WORK/cg/err") || rc=$?
  check "상한을 넘는 저장소는 경고하고 표본 없이 수집한다" \
    "$rc/$(printf '%s' "$cfg" | jq -r '.cost_samples == ""')/$(grep -c '바이트를 넘어' "$WORK/cg/err")" "0/true/1"
  # root 는 권한 비트를 무시하므로 읽을 수 없는 저장소를 만들 수 없다.
  [ "$(id -u)" = "0" ] && return 0
  printf '{}\n' > "$f"
  chmod 000 "$f"
  rc=0
  cfg=$(route_gather_context "$req" /seat 2>"$WORK/cg/err") || rc=$?
  check "읽을 수 없는 저장소는 경고하고 표본 없이 수집한다" \
    "$rc/$(printf '%s' "$cfg" | jq -r '.cost_samples == ""')/$(grep -c '읽을 수 없어' "$WORK/cg/err")" "0/true/1"
  chmod 600 "$f"
}
tr_in_run "$TR_RUN_SH" tr_cost_gather_case

# ===========================================================================
# 임대 표
# ===========================================================================
T="$WORK/lt"
mkdir -p "$T"
tnew() { local d="$T/$1"; rm -rf "$d"; printf '%s' "$d"; }

d=$(tnew absent)
out=$(txn "$d" 'USE([UA("a"; 0.1; 1.2), UA("b"; 0.1; 1.2)])')
expect "부재 표에서 쓰지 않는 결정" "$out" '.verdict == "WAIT" and (has("txn") | not)'
check "쓰지 않는 결정 뒤 표 디렉터리가 없다" "$([ -e "$d" ] && printf 있음 || printf 없음)" "없음"
out=$(txn "$d" '.')
expect "부재 표에서 첫 부여" "$out" '.verdict == "GRANT" and .basis == "first" and (.nonce | test("^[0-9a-f]{32}$"))'
check "첫 부여 뒤 임대 파일 하나" "$(count_files "$d")" 1
f=$(ls "$d"/*.lease)
expect "임대 파일은 보유자와 부여 필드를 싣는다" "$(cat "$f")" \
  ".kind == \"grant\" and .holders[0].pid == $TR_HOLDER and .schema == \"$LEASE_SCHEMA\" and .run_id == \"r1\" and .lineage == \"S1\""
check "임대 파일 이름은 인코딩된 키" "$(basename "$f")" "r1+%531.lease"

corrupt_case() {
  # corrupt_case <이름> <파일 내용을 쓰는 명령>
  local d
  d=$(tnew "c-$1")
  mkdir -p "$d"
  eval "$2"
  out=$(txn "$d" '.')
  expect "깨진 표($1) → PARK lease-table-corrupt" "$out" \
    '.verdict == "PARK" and .reason == "lease-table-corrupt" and (.recovery | test("mv .*[.]quarantine"))'
}
corrupt_case "파싱 불가" 'printf "{" > "$d/r9+x.lease"'
corrupt_case "모르는 스키마" 'put_lease "$d" r9 S9 grant a "$RES_JSON" "$TR_HOLDER" "$TR_HOLDER_FP"; f=$(ls "$d"/*.lease); jq -c ".schema = \"cc-cmds-lease v9\"" "$f" > "$f.n"; mv "$f.n" "$f"'
corrupt_case "잘린 파일" 'put_lease "$d" r9 S9 grant a "$RES_JSON" "$TR_HOLDER" "$TR_HOLDER_FP"; f=$(ls "$d"/*.lease); head -c 40 "$f" > "$f.n"; mv "$f.n" "$f"'
corrupt_case "키 불일치" 'put_lease "$d" r9 S9 grant a "$RES_JSON" "$TR_HOLDER" "$TR_HOLDER_FP"; mv "$d"/*.lease "$d/r9+%538.lease"'
corrupt_case "정수 아닌 예약" 'put_lease "$d" r9 S9 grant a "{\"five_hour\":1.5,\"seven_day\":2}" "$TR_HOLDER" "$TR_HOLDER_FP"'
d=$(tnew c-shift)
mkdir -p "$d"
printf '{' > "$d/r9+x.lease"
expect "깨진 표에서 교대는 좌석 폴백" "$(txn "$d" 'REQ({kind: "shift", lineage: "shift#1"})')" '.verdict == "GRANT" and .basis == "shift-seat-fallback"'
check "좌석 폴백은 임대를 쓰지 않는다" "$(count_files "$d")" 1
d=$(tnew c-own)
mkdir -p "$d"
printf '{' > "$d/$(tr_key r1 S1).lease"
expect "자기 파일이 깨지면 PARK own-lease-corrupt" "$(txn "$d" '.')" '.verdict == "PARK" and .reason == "own-lease-corrupt"'
d=$(tnew c-own-shift)
mkdir -p "$d"
printf '{' > "$d/$(tr_key r1 'shift#1').lease"
expect "교대 자기 파일이 깨지면 좌석 폴백" "$(txn "$d" 'REQ({kind: "shift", lineage: "shift#1"})')" '.basis == "shift-seat-fallback"'
d=$(tnew c-live)
live_lease "$d" r1 S1 a
printf '{' > "$d/r9+x.lease"
expect "깨진 표에서도 살아 있는 자기 임대의 유지는 진행한다" "$(txn "$d" 'REQ({event: "crash-retry"})')" '.verdict == "GRANT" and .basis == "sticky"'
expect "깨진 표에서도 살아 있는 자기 임대의 재개는 진행한다" "$(txn "$d" 'REQ({event: "resume"})')" '.verdict == "GRANT" and .basis == "resume-bound"'
# 살아 있는 소진 임대 위의 이관 GRANT 는 그 계보의 기록을 새 계정 하나로 바꿔 쓴다 — 원
# 계정 그룹의 예약 합계에 그 계보 몫이 남지 않는다.
d=$(tnew mig-live)
live_lease "$d" r1 S1 a
expect "살아 있는 소진 임대의 재개 거래는 b 로 옮긴다" \
  "$(txn "$d" '.usage.accounts[0].windows.seven_day.utilization = 1.1 | REQ({event: "resume"})')" \
  '.verdict == "GRANT" and .basis == "resume-migrated" and .account == "b" and .migrated.from == "a" and .fresh == true'
check "이관 뒤 그 계보의 임대 파일은 하나" "$(count_files "$d")" 1
check "이관 뒤 그 계보의 계정은 b" "$(jq -r '.account' "$d"/*.lease)" b
check "이관 뒤 a 의 예약 합계에 그 계보 몫이 없다" \
  "$(jq -s '[.[] | select(.account == "a") | .reservation_bp.seven_day] | add // 0' "$d"/*.lease)" 0
d=$(tnew c-stale)
dead_lease "$d" r1 S1 a
printf '{' > "$d/r9+x.lease"
expect "깨진 표에서 stale 자기 임대의 재시도는 PARK" "$(txn "$d" 'REQ({event: "crash-retry"})')" '.verdict == "PARK" and .reason == "lease-table-corrupt"'
expect "깨진 표에서 stale 자기 임대의 재개는 PARK" "$(txn "$d" 'REQ({event: "resume", bound_account: "a"})')" '.verdict == "PARK" and .reason == "lease-table-corrupt"'
d=$(tnew c-oldschema)
put_lease "$d" r9 S9 grant a "$RES_JSON" "$TR_HOLDER" "$TR_HOLDER_FP"
f=$(ls "$d"/*.lease)
jq -c '.schema = "cc-cmds-lease v0"' "$f" > "$f.n"
mv "$f.n" "$f"
tr_age "$f" 978307200
expect "부팅 전 mtime 이어도 파싱되는 모르는 스키마는 깨짐" "$(txn "$d" '.' --boot-epoch "$((NOW - 600))")" '.verdict == "PARK" and .reason == "lease-table-corrupt"'

# stale-깨짐: 부팅 전 파싱 불가 파일은 제외·보고·보존, 현 부팅이면 PARK.
d=$(tnew stale-corrupt)
mkdir -p "$d"
printf '' > "$d/r9+x.lease"
tr_age "$d/r9+x.lease" 978307200
out=$(txn "$d" '.' --boot-epoch "$((NOW - 600))")
expect "부팅 전 파싱 불가 파일은 PARK 없이 보고된다" "$out" ".verdict == \"GRANT\" and .stale_corrupt == [\"$d/r9+x.lease\"]"
check "부팅 전 파싱 불가 파일은 디스크에 남는다" "$([ -f "$d/r9+x.lease" ] && printf 있음)" "있음"
d=$(tnew stale-corrupt-noboot)
mkdir -p "$d"
printf '' > "$d/r9+x.lease"
tr_age "$d/r9+x.lease" 978307200
expect "부팅 시각이 비면 건너뛰지 않고 PARK" "$(txn "$d" '.')" '.verdict == "PARK" and .reason == "lease-table-corrupt"'
d=$(tnew stale-corrupt-current)
mkdir -p "$d"
printf '' > "$d/r9+x.lease"
expect "현 부팅의 파싱 불가 파일은 PARK" "$(txn "$d" '.' --boot-epoch "$((NOW - 600))")" '.verdict == "PARK" and .reason == "lease-table-corrupt"'

# 대기 항목과 대기 프리미티브.
d=$(tnew waits)
wput() { bash "$TR_ROUTE" lease-wait-put --table "$d" --now "$NOW" --run-id "$1" --lineage "$2" --account a --config-dir /h/.claude-a --holder "$TR_HOLDER"; }
w1=$(wput r1 S1)
w2=$(wput r1 S2)
check "lease-wait-put 의 seq 는 1 씩 는다" "$(printf '%s' "$w1" | jq -r .seq),$(printf '%s' "$w2" | jq -r .seq)" "1,2"
expect "대기 항목은 예약을 싣지 않는다" "$w1" '.kind == "wait" and (has("reservation_bp") | not)'
w1b=$(wput r1 S1)
check "같은 키의 대기 항목은 자리를 지킨다" "$(printf '%s' "$w1b" | jq -r .seq)" 1
leases=$(tr_table_json "$d")
expect "예약 없는 대기 항목만 있는 표는 유효" "$leases" '.state == "valid" and (.items | length) == 2'
out=$(ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.1)]) | REQ({run_id: "r5"})' | jq -c --argjson l "$leases" '.leases = $l' | bash "$TR_ROUTE" classify)
expect "예약 없는 대기 항목은 Σ 에 0" "$out" '.groups[0].sigma == {five_hour: 0, seven_day: 0} and .groups[0].count == 2'
out=$(ctx 'ONLY(["a"]) | USE([]) | REQ({run_id: "r5"})' | jq -c --argjson l "$leases" '.leases = $l' | bash "$TR_ROUTE" admit)
expect "예약 없는 대기 항목도 미지 그룹 상한에 센다" "$out" '.[0].admitted == false and .[0].failed == ["unknown-concurrency"]'
rc=0; bash "$TR_ROUTE" lease-wait-drop "$d" r1 S2 wrong-nonce || rc=$?
check "nonce 가 다른 lease-wait-drop 은 rc 0" "$rc" 0
check "nonce 가 다른 lease-wait-drop 은 지우지 않는다" "$(count_files "$d")" 2
bash "$TR_ROUTE" lease-wait-drop "$d" r1 S2 "$(printf '%s' "$w2" | jq -r .nonce)"
check "맞는 nonce 의 lease-wait-drop 은 지운다" "$(count_files "$d")" 1
live_lease "$d" r1 S3 a
rc=0; wput r1 S3 >/dev/null 2>&1 || rc=$?
check "부여가 있는 키의 lease-wait-put 은 거부" "$rc" 1

# 대기 항목의 스테이지 종류. `--kind` 가 없거나 비면 null 이고, 같은 키에 다시 넣으면
# seq 는 그대로이고 종류는 이번 값이다.
dk=$(tnew waitkinds)
kput() { bash "$TR_ROUTE" lease-wait-put --table "$dk" --now "$NOW" --run-id r1 --lineage "$1" --account a --config-dir /h/.claude-a --holder "$TR_HOLDER" "${@:2}"; }
k0=$(kput K0)
expect "lease-wait-put --kind 없이는 stage_kind 가 null" "$k0" 'has("stage_kind") and .stage_kind == null'
k1=$(kput K1 --kind implement)
expect "lease-wait-put --kind implement 는 stage_kind implement" "$k1" '.stage_kind == "implement" and .seq == 2'
expect "빈 --kind 는 stage_kind null" "$(kput K2 --kind '')" '.stage_kind == null and .seq == 3'
k1b=$(kput K1 --kind review)
expect "같은 키에 다시 넣으면 seq 는 그대로이고 종류는 이번 값" "$k1b" '.seq == 2 and .stage_kind == "review"'
expect "종류 없이 다시 넣으면 종류는 null 로 덮인다" "$(kput K1)" '.seq == 2 and .stage_kind == null'
expect "종류 실은 대기 항목도 예약을 싣지 않는다" "$k1" '(has("reservation_bp") | not)'
kput K1 --kind implement >/dev/null
out=$(ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.1)]) | REQ({run_id: "r5"})' | jq -c --argjson l "$(tr_table_json "$dk")" '.leases = $l' | bash "$TR_ROUTE" classify)
expect "종류 실은 대기 항목도 Σ 에 0" "$out" '.groups[0].sigma == {five_hour: 0, seven_day: 0} and .groups[0].count == 3'

# `--group` 은 그룹의 대표 계정(그 그룹에 드는 enabled 계정 중 가장 작은 id)을 고른다.
GW="$WORK/gwait"
mkdir -p "$GW/state/cc-lane"
jq -cn --arg h "$HOME" '{schema: "cc-lane-accounts v1", accounts: [
    {id: "c", config_dir: ($h + "/.claude-c"), label: "c", interactive_reserved: false, unattended: "enabled", added_at: 0},
    {id: "b", config_dir: ($h + "/.claude-b"), label: "b", interactive_reserved: false, unattended: "enabled", added_at: 0},
    {id: "a", config_dir: ($h + "/.claude-a"), label: "a", interactive_reserved: false, unattended: "disabled", added_at: 0}]}' > "$GW/inv.json"
jq -cn --argjson now "$NOW" --arg h "$HOME" '{schema: "cc-lane-usage v1", written_at_epoch: $now, publish_interval_s: 300,
    accounts: [("a", "b") as $i | {id: $i, config_dir: ($h + "/.claude-" + $i), org_hash: "h1", login: "ok", status: "allowed"}]}' \
  > "$GW/state/cc-lane/usage.json"
gput() {
  # gput <키 lineage> <그룹> [추가 인자…]
  local lin="$1" g="$2"
  shift 2
  XDG_STATE_HOME="$GW/state" bash "$TR_ROUTE" lease-wait-put --table "$GW/t" --now "$NOW" --run-id r1 --lineage "$lin" \
    --group "$g" --inventory "$GW/inv.json" --holder "$TR_HOLDER" "$@"
}
out=$(gput G1 org:h1)
expect "--group 조직 그룹의 대표는 enabled 중 가장 작은 id" "$out" '.kind == "wait" and .account == "b" and (.config_dir | endswith("/.claude-b"))'
out=$(gput G2 acct:c)
expect "--group 단독 계정 그룹의 대표는 그 계정" "$out" '.account == "c"'
check "--group 대기 항목도 도착 순서의 seq" "$(printf '%s' "$out" | jq -r .seq)" 2
rc=0; gput G3 acct:a >/dev/null 2>&1 || rc=$?
check "--group 에 enabled 계정이 없으면 rc 3" "$rc" 3
rc=0; gput G4 org:zz >/dev/null 2>&1 || rc=$?
check "--group 에 드는 계정이 없으면 rc 3" "$rc" 3
check "고를 계정이 없는 --group 은 쓰지 않는다" "$(count_files "$GW/t")" 2
rc=0; gput G5 org:h1 --account b >/dev/null 2>&1 || rc=$?
check "--group 과 --account 를 함께 주면 rc 2" "$rc" 2
rc=0; XDG_STATE_HOME="$GW/state" bash "$TR_ROUTE" lease-wait-put --table "$GW/t" --now "$NOW" --run-id r1 --lineage G6 \
  --group org:h1 --holder "$TR_HOLDER" >/dev/null 2>&1 || rc=$?
check "--group 에 --inventory 가 없으면 rc 2" "$rc" 2
printf '{"schema":' > "$GW/bad.json"
rc=0; XDG_STATE_HOME="$GW/state" bash "$TR_ROUTE" lease-wait-put --table "$GW/t" --now "$NOW" --run-id r1 --lineage G7 \
  --group org:h1 --inventory "$GW/bad.json" --holder "$TR_HOLDER" >/dev/null 2>&1 || rc=$?
check "--group 의 인벤토리가 깨지면 rc 3" "$rc" 3
d=$(tnew wait-null)
live_lease "$d" r2 S1 a
live_lease "$d" r3 S1 b
out=$(txn "$d" 'USE([])')
expect "until 없는 대기" "$out" '.verdict == "WAIT" and .until_epoch == null'
check "until 없는 대기는 파일을 쓰지 않는다" "$(count_files "$d")" 2
d=$(tnew wait-grant)
put_lease "$d" r1 S1 wait a null "$TR_HOLDER" "$TR_HOLDER_FP" 1 n-wait
out=$(txn "$d" 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)])')
expect "대기자가 부여로 바뀐다" "$out" '.verdict == "GRANT" and .nonce != "n-wait"'
check "대기에서 부여로 바뀌어도 파일은 하나" "$(count_files "$d")" 1
leases=$(tr_table_json "$d")
out=$(ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({run_id: "r5"})' | jq -c --argjson l "$leases" '.leases = $l' | bash "$TR_ROUTE" classify)
expect "대기 → 부여 뒤 Σ 는 부여 예약 한 번" "$out" ".groups[0].sigma.seven_day == $TR7 and .groups[0].count == 1"

# 교대의 락 대기 초과·재검증 실패는 좌석 폴백, 나머지는 WAIT.
d=$(tnew force-reval)
out=$(ctx '.' | env TRH_REVAL=fail bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "재검증 실패 → WAIT lease-contention" "$out" '.verdict == "WAIT" and .reason == "lease-contention"'
check "재검증 실패 뒤 자기 항목이 지워진다" "$(count_files "$d")" 0
out=$(ctx 'REQ({kind: "shift", lineage: "shift#1"}) | USE([])' | env TRH_REVAL=fail bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "교대의 재검증 실패는 좌석 폴백" "$out" '.verdict == "GRANT" and .basis == "shift-seat-fallback"'
check "교대 좌석 폴백 뒤 임대가 없다" "$(count_files "$d")" 0

# 생존 네 갈래와 Σ.
tr_alive_case() {
  local d="$T/alive" leases rc
  . "$TR_ORCH/liveness.sh"
  . "$TR_ROUTE"
  mkdir -p "$d"
  put_lease "$d" r2 L1 grant a "$RES_JSON" "$TR_HOLDER" "$TR_HOLDER_FP"
  put_lease "$d" r2 L2 grant a "$RES_JSON" "$TR_DEAD" "$TR_DEAD_FP"
  put_lease "$d" r2 L3 grant a "$RES_JSON" "$TR_HOLDER" "Thu Jan 1 00:00:00 1970"
  leases=$(route__table_read "$d" "")
  expect "살아 있는 보유자의 임대는 산다" "$leases" 'any(.items[]; .lineage == "L1" and .live == true)'
  expect "죽은 pid 의 임대는 stale" "$leases" 'any(.items[]; .lineage == "L2" and .live == false)'
  expect "지문이 다른 pid 는 재사용이라 stale" "$leases" 'any(.items[]; .lineage == "L3" and .live == false)'
  out=$(ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.1)]) | REQ({run_id: "r5"})' | jq -c --argjson l "$leases" '.leases = $l' | bash "$TR_ROUTE" classify)
  expect "Σ 는 살아 있는 임대만 센다" "$out" ".groups[0].sigma.seven_day == $TR7"
  rm -f "$d/$(route__key r2 L1).lease"
  leases=$(route__table_read "$d" "")
  expect "반납된 임대는 표에서 빠진다" "$leases" '([.items[] | select(.live)] | length) == 0'
  route__fp() { :; }
  rc=0; route__alive "$TR_HOLDER" "whatever" || rc=$?
  check "빈 지문과 kill -0 성공은 산다" "$rc" 0
  rc=0; route__alive "$TR_DEAD" "whatever" || rc=$?
  check "빈 지문과 kill -0 실패는 죽음" "$rc" 1
}
( tr_alive_case )

# 반납, release-run, 재부여, 멱등 부여, route_lease_of.
d=$(tnew release)
live_lease "$d" r1 S1 a
rc=0; bash "$TR_ROUTE" lease-release "$d" r1 S1 wrong || rc=$?
check "nonce 불일치 반납은 rc 0" "$rc" 0
check "nonce 불일치 반납은 지우지 않는다" "$(count_files "$d")" 1
rc=0; bash "$TR_ROUTE" lease-release "$d" r1 S9 n-r1-S9 || rc=$?
check "없는 임대의 반납은 rc 0" "$rc" 0
bash "$TR_ROUTE" lease-release "$d" r1 S1 n-r1-S1
check "맞는 nonce 의 반납은 지운다" "$(count_files "$d")" 0
check "반납 뒤 락이 남지 않는다" "$([ -e "$d/.lock" ] && printf 있음 || printf 없음)" "없음"
d=$(tnew release-run)
live_lease "$d" r1 S1 a
live_lease "$d" r1 S2 a
live_lease "$d" r1x S1 a
live_lease "$d" r2 S1 a
bash "$TR_ROUTE" lease-release-run "$d" r1
check "release-run 은 그 런의 임대만 지운다" "$(ls "$d" | sort | tr '\n' ' ')" "r1x+%531.lease r2+%531.lease "
rc=0; bash "$TR_ROUTE" lease-release-run "$d" .hidden || rc=$?
check "점으로 시작하는 run_id 는 거부" "$rc" 2

# 멈춘 스테이지의 보호 기록. 임대 표의 형제 `holds/` 에 쓰고, 고정 예시 입력이면 본문이
# 그 예시와 바이트까지 같다. cc-lane 의 판독기 시험이 같은 예시를 유효한 기록 하나로 읽는다.
HH="$WORK/halt-hold"
mkdir -p "$HH/pace/leases"
hhput() {
  # hhput <run_id> <key> <run_dir> [추가 인자…]
  local r="$1" k="$2" rd="$3"
  shift 3
  bash "$TR_ROUTE" halt-hold-put --table "$HH/pace/leases" --run-id "$r" --key "$k" --lineage "B:$k#1" \
    --account u6 --config-dir /Users/example/.claude-u6 --session-id 00000000-0000-4000-8000-000000000000 \
    --run-dir "$rd" --halted-at 1792682789 "$@"
}
hhcount() { local n=0 f; for f in "$HH/pace/holds"/*.hold; do [ -e "$f" ] && n=$((n + 1)); done; printf '%s' "$n"; }
check "보호 디렉터리는 첫 쓰기 전에 없다" "$([ -e "$HH/pace/holds" ] && printf 있음 || printf 없음)" "없음"
rc=0; hhput 20261022-5ac0f2a9 D1 /Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9 || rc=$?
check "halt-hold-put 은 rc 0" "$rc" 0
check "보호 디렉터리는 임대 표의 형제로 생긴다" "$([ -d "$HH/pace/holds" ] && printf 있음 || printf 없음)" "있음"
check "보호 기록 이름은 run_id 와 key 를 rt_enc 로 인코딩한다" "$(ls "$HH/pace/holds")" "$(tr_key 20261022-5ac0f2a9 D1).hold"
check "보호 기록 이름의 대문자 키는 인코딩된다" "$(tr_key 20261022-5ac0f2a9 D1)" "20261022-5ac0f2a9+%441"
check "고정 예시 입력의 본문은 고정 예시와 바이트까지 같다" "$(cat "$HH/pace/holds/$(tr_key 20261022-5ac0f2a9 D1).hold")" \
  '{"schema":"cc-cmds-hold v1","run_id":"20261022-5ac0f2a9","key":"D1","lineage":"B:D1#1","account":"u6","config_dir":"/Users/example/.claude-u6","session_id":"00000000-0000-4000-8000-000000000000","run_dir":"/Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9","halted_at_epoch":1792682789}'
check "보호 디렉터리에 임시 파일이 남지 않는다" "$(ls -A "$HH/pace/holds" | grep -c '^\.' || true)" "0"
check "보호 기록은 임대 표에 아무것도 넣지 않는다" "$(ls -A "$HH/pace/leases" | grep -c . || true)" "0"
mkdir -p "$HH/run/live" "$HH/run/done1" "$HH/run/empty-done"
printf 'ended\n' > "$HH/run/done1/done"
: > "$HH/run/empty-done/done"
hhput rlive S1 "$HH/run/live"
check "다음 쓰기는 run_dir 가 없는 고정 예시 기록을 치운다" "$(ls "$HH/pace/holds")" "$(tr_key rlive S1).hold"
hhput rdone S1 "$HH/run/done1"
check "쓰는 기록 자신은 끝난 런이어도 그 쓰기에서 치우지 않는다" "$(hhcount)" "2"
hhput rempty S1 "$HH/run/empty-done"
hhput rgone S1 "$HH/run/gone"
check "쓰기마다 다른 기록 가운데 끝난 런의 기록을 치운다" "$(ls "$HH/pace/holds" | LC_ALL=C sort | tr '\n' ' ')" \
  "$(printf '%s\n' "$(tr_key rempty S1).hold" "$(tr_key rgone S1).hold" "$(tr_key rlive S1).hold" | LC_ALL=C sort | tr '\n' ' ')"
hhput rlive S1 "$HH/run/live" --account u7 --config-dir /Users/example/.claude-u7
expect "같은 키의 다시 쓰기는 덮어쓴다" "$(cat "$HH/pace/holds/$(tr_key rlive S1).hold")" '.account == "u7" and .config_dir == "/Users/example/.claude-u7"'
check "쓰기는 끝난 런과 run_dir 가 없는 기록을 치운다" "$(ls "$HH/pace/holds" | LC_ALL=C sort | tr '\n' ' ')" \
  "$(printf '%s\n' "$(tr_key rempty S1).hold" "$(tr_key rlive S1).hold" | LC_ALL=C sort | tr '\n' ' ')"
check "done 이 비어 있는 런과 끝나지 않은 런의 기록은 남는다" "$(hhcount)" "2"
for hh_bad in "--config-dir relative/dir" "--run-dir relative/run" "--halted-at 12x" "--account ''" "--bogus x"; do
  rc=0; eval "hhput rbad S1 \"$HH/run/live\" $hh_bad" >/dev/null 2>&1 || rc=$?
  check "halt-hold-put 은 잘못된 인자($hh_bad)를 rc 2 로 거부한다" "$rc" 2
done
check "거부된 쓰기는 기록을 남기지 않는다" "$([ -e "$HH/pace/holds/$(tr_key rbad S1).hold" ] && printf 있음 || printf 없음)" "없음"
rc=0; bash "$TR_ROUTE" halt-hold-drop --table "$HH/pace/leases" --run-id rlive --key S1 || rc=$?
check "halt-hold-drop 은 그 키의 기록을 지운다" "$rc:$([ -e "$HH/pace/holds/$(tr_key rlive S1).hold" ] && printf 있음 || printf 없음)" "0:없음"
check "halt-hold-drop 은 다른 키의 기록을 남긴다" "$(hhcount)" "1"
rc=0; bash "$TR_ROUTE" halt-hold-drop --table "$HH/pace/leases" --run-id rnone --key S9 || rc=$?
check "없는 키의 halt-hold-drop 은 rc 0" "$rc" 0
rc=0; bash "$TR_ROUTE" halt-hold-drop --table "$WORK/no-such/leases" --run-id rnone --key S9 || rc=$?
check "보호 디렉터리가 없어도 halt-hold-drop 은 rc 0" "$rc" 0

# 런의 시각 발행 고정 기록. 임대 표의 형제 `visual-pins/` 에 쓰고, 고정 예시 입력이면
# 파일 전체가 그 예시 본문에 줄바꿈 하나를 더한 것과 바이트까지 같다. cc-lane 의 판독기
# 시험이 같은 예시를 유효한 기록 하나로 읽는다.
VP="$WORK/visual-pin"
mkdir -p "$VP/pace/leases"
vpput() {
  # vpput <run_id> <run_dir> [추가 인자…]
  local r="$1" rd="$2"
  shift 2
  bash "$TR_ROUTE" visual-pin-put --table "$VP/pace/leases" --run-id "$r" --account u7 \
    --run-dir "$rd" --pinned-at 1792682789 "$@"
}
vpname() { local k; k=$(tr_key "$1" x); printf '%s.pin' "${k%+*}"; }
vpcount() { local n=0 f; for f in "$VP/pace/visual-pins"/*.pin; do [ -e "$f" ] && n=$((n + 1)); done; printf '%s' "$n"; }
check "시각 고정 디렉터리는 첫 쓰기 전에 없다" "$([ -e "$VP/pace/visual-pins" ] && printf 있음 || printf 없음)" "없음"
rc=0; vpput 20261022-5ac0f2a9 /Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9 || rc=$?
check "visual-pin-put 은 rc 0" "$rc" 0
check "시각 고정 디렉터리는 임대 표의 형제로 생긴다" "$([ -d "$VP/pace/visual-pins" ] && printf 있음 || printf 없음)" "있음"
check "시각 고정 기록 이름은 run_id 를 rt_enc 로 인코딩한다" "$(ls "$VP/pace/visual-pins")" "20261022-5ac0f2a9.pin"
printf '%s\n' '{"schema":"cc-cmds-visual-pin v1","run_id":"20261022-5ac0f2a9","account":"u7","run_dir":"/Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9","pinned_at_epoch":1792682789}' > "$VP/expected.pin"
check "고정 예시 입력의 파일 전체는 예시 본문과 줄바꿈 하나와 바이트까지 같다" \
  "$(cmp -s "$VP/expected.pin" "$VP/pace/visual-pins/20261022-5ac0f2a9.pin" && printf 같음 || printf 다름)" "같음"
check "시각 고정 디렉터리에 임시 파일이 남지 않는다" "$(ls -A "$VP/pace/visual-pins" | grep -c '^\.' || true)" "0"
check "시각 고정 기록은 임대 표에 아무것도 넣지 않는다" "$(ls -A "$VP/pace/leases" | grep -c . || true)" "0"
mkdir -p "$VP/run/live" "$VP/run/done1" "$VP/run/empty-done"
printf 'ended\n' > "$VP/run/done1/done"
: > "$VP/run/empty-done/done"
vpput R1x "$VP/run/live"
check "시각 고정 기록 이름의 대문자 run_id 는 인코딩된다" "$(vpname R1x)" "%521x.pin"
check "다음 쓰기는 run_dir 가 없는 고정 예시 기록을 치운다" "$(ls "$VP/pace/visual-pins")" "$(vpname R1x)"
vpput rdone "$VP/run/done1"
check "쓰는 시각 고정 기록 자신은 끝난 런이어도 그 쓰기에서 치우지 않는다" "$(vpcount)" "2"
vpput rempty "$VP/run/empty-done"
vpput rgone "$VP/run/gone"
check "쓰기마다 다른 시각 고정 기록 가운데 끝난 런의 기록을 치운다" "$(ls "$VP/pace/visual-pins" | LC_ALL=C sort | tr '\n' ' ')" \
  "$(printf '%s\n' "$(vpname rempty)" "$(vpname rgone)" "$(vpname R1x)" | LC_ALL=C sort | tr '\n' ' ')"
vpput R1x "$VP/run/live" --account u9
expect "같은 런의 다시 쓰기는 덮어쓴다" "$(cat "$VP/pace/visual-pins/$(vpname R1x)")" '.account == "u9" and .run_id == "R1x"'
check "시각 고정 쓰기는 끝난 런과 run_dir 가 없는 기록을 치운다" "$(ls "$VP/pace/visual-pins" | LC_ALL=C sort | tr '\n' ' ')" \
  "$(printf '%s\n' "$(vpname rempty)" "$(vpname R1x)" | LC_ALL=C sort | tr '\n' ' ')"
check "done 이 비어 있는 런과 끝나지 않은 런의 시각 고정 기록은 남는다" "$(vpcount)" "2"
for vp_bad in "--run-dir relative/run" "--pinned-at 12x" "--pinned-at ''" "--account ''" "--bogus x" "--account"; do
  rc=0; eval "vpput rbad \"$VP/run/live\" $vp_bad" >/dev/null 2>&1 || rc=$?
  check "visual-pin-put 은 잘못된 인자($vp_bad)를 rc 2 로 거부한다" "$rc" 2
done
check "거부된 시각 고정 쓰기는 기록을 남기지 않는다" "$([ -e "$VP/pace/visual-pins/$(vpname rbad)" ] && printf 있음 || printf 없음)" "없음"
for vp_run in "" ".hidden"; do
  rc=0; vpput "$vp_run" "$VP/run/live" >/dev/null 2>&1 || rc=$?
  check "visual-pin-put 은 run_id '$vp_run' 을 rc 2 로 거부한다" "$rc" 2
done
check "run_id 거부는 기록을 남기지 않는다" "$(vpcount)" "2"
rc=0; bash "$TR_ROUTE" visual-pin-put --run-id rnotable --account u7 --run-dir "$VP/run/live" --pinned-at 1 || rc=$?
check "visual-pin-put 은 --table 없이 rc 2" "$rc" 2
mkdir -p "$VP/ro/pace/leases"
chmod 555 "$VP/ro/pace"
rc=0; bash "$TR_ROUTE" visual-pin-put --table "$VP/ro/pace/leases" --run-id rro --account u7 --run-dir "$VP/run/live" --pinned-at 1 || rc=$?
chmod 755 "$VP/ro/pace"
check "시각 고정 디렉터리를 만들 수 없으면 rc 4" "$rc" 4
check "사용법 줄은 visual-pin-put 을 싣는다" "$(bash "$TR_ROUTE" 2>&1 | grep -c 'halt-hold-drop|visual-pin-put|' || true)" "1"
d=$(tnew reassign)
live_lease "$d" r1 S1 a
out=$(txn "$d" 'USE([UA("a"; 0.1; 0.1), UA("b"; 0.2; 0.2)]) | REQ({event: "limit-reclaim"})')
expect "재부여는 같은 키를 교체한다" "$out" '.verdict == "GRANT" and .basis == "reassigned-after-limit" and .account == "b"'
expect "재부여는 nonce 를 새로 낸다" "$(cat "$d/$(tr_key r1 S1).lease")" '.account == "b" and .nonce != "n-r1-S1" and (.nonce | length) == 32'
check "재부여 뒤 파일은 하나" "$(count_files "$d")" 1
d=$(tnew idem)
live_lease "$d" r1 S1 a
S="$WORK/sync-idem"
mkdir -p "$S"
out=$(ctx 'REQ({nonce: "n-r1-S1"})' | env TRH_REVALIDATE="touch '$S/with'" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "nonce 를 든 멱등 부여는 같은 임대" "$out" '.verdict == "GRANT" and .nonce == "n-r1-S1" and .account == "a"'
check "nonce 를 든 멱등 부여는 재검증하지 않는다" "$([ -e "$S/with" ] && printf 있음 || printf 없음)" "없음"
out=$(ctx '.' | env TRH_REVALIDATE="touch '$S/without'" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "nonce 없는 멱등 반환도 같은 임대" "$out" '.verdict == "GRANT" and .nonce == "n-r1-S1"'
check "nonce 없는 멱등 반환은 재검증을 거친다" "$([ -e "$S/without" ] && printf 있음 || printf 없음)" "있음"
expect "route_lease_of 는 그 계보의 임대" "$(bash "$TR_ROUTE" lease-of "$d" r1 S1)" '.account == "a" and .run_id == "r1"'
rc=0; out=$(bash "$TR_ROUTE" lease-of "$d" r1 S9) || rc=$?
check "없는 계보의 route_lease_of 는 빈 값 rc 0" "$rc:$out" "0:"
printf '{' > "$d/$(tr_key r1 S8).lease"
rc=0; out=$(bash "$TR_ROUTE" lease-of "$d" r1 S8) || rc=$?
check "깨진 기록의 route_lease_of 는 빈 값 rc 1" "$rc:$out" "1:"

# 보유자 규칙.
d=$(tnew holders)
ctx '.' > "$WORK/ctx-plain.json"
rc=0; bash -c 'exec bash "$0" lease-txn --table "$1" --now "$2" --boot-epoch "" --holder "$$" < "$3"' "$TR_ROUTE" "$d" "$NOW" "$WORK/ctx-plain.json" >/dev/null 2>&1 || rc=$?
check "자기 \$\$ 보유자는 rc 2" "$rc" 2
rc=0; bash "$TR_ROUTE" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_DEAD" < "$WORK/ctx-plain.json" >/dev/null 2>&1 || rc=$?
check "죽은 보유자는 rc 2" "$rc" 2
rc=0; env TRH_FP_EMPTY_PID="$TR_HOLDER" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" < "$WORK/ctx-plain.json" >/dev/null 2>&1 || rc=$?
check "지문을 읽을 수 없는 보유자는 rc 2" "$rc" 2
rc=0; bash "$TR_ROUTE" lease-txn --table "$d" --now "$NOW" --boot-epoch "" < "$WORK/ctx-plain.json" >/dev/null 2>&1 || rc=$?
check "보유자 없는 거래는 rc 2" "$rc" 2
check "거부된 거래는 아무것도 쓰지 않는다" "$([ -e "$d" ] && printf 있음 || printf 없음)" "없음"

# 모르는 kind.
out=$(decide "ONLY([\"a\", \"b\"]) | USE([UA(\"a\"; 0.1; 0.1), UA(\"b\"; 0.2; 0.2)]) | ITEMS([LR(\"r2\"; \"S9\"; \"a\"; \"future\"; {five_hour: 0, seven_day: 7000}; true; 1)])")
expect "예약 있는 모르는 kind 는 Σ 에 센다" "$out" '.verdict == "GRANT" and .account == "b"'
out=$(decide "ONLY([\"a\", \"b\"]) | USE([UA(\"a\"; 0.1; 0.1), UA(\"b\"; 0.2; 0.2)]) | ITEMS([LR(\"r2\"; \"S9\"; \"a\"; \"future\"; null; true; 1)])")
expect "예약 없는 모르는 kind 는 무시한다" "$out" '.verdict == "GRANT" and .account == "a"'
d=$(tnew future)
put_lease "$d" r2 S9 future a '{"five_hour":0,"seven_day":7000}' "$TR_HOLDER" "$TR_HOLDER_FP"
put_lease "$d" r3 S9 future b null "$TR_HOLDER" "$TR_HOLDER_FP"
expect "모르는 kind 가 든 표는 깨짐이 아니다" "$(tr_table_json "$d")" '.state == "valid" and (.items | length) == 2'
out=$(txn "$d" 'USE([UA("a"; 0.1; 0.1), UA("b"; 0.2; 0.2)])')
expect "거래도 예약 있는 모르는 kind 를 센다" "$out" '.verdict == "GRANT" and .account == "b"'

# 키 인코더.
tr_enc_case() {
  . "$TR_ROUTE"
  local s e all="" folded n ok_all=1
  for s in S1 s1 'shift#1' shift_1 'a+b' 'a%2Bb' 'a b' 'a/b' 'Ab' 'aB' 'run.id' '-x' '~y' 'Ä'; do
    e=$(route__enc "$s")
    case "$e" in
      *[!a-z0-9._~%-]*) [ -n "$(printf '%s' "$e" | sed -E 's/%[0-9A-F]{2}//g' | tr -d 'a-z0-9._~-')" ] && ok_all=0 ;;
    esac
    [ "$(route__dec "$e")" = "$s" ] || ok_all=0
    all=$(printf '%s\n%s' "$all" "$e")
  done
  check "인코딩은 [a-z0-9._~-] 와 %XX 뿐이고 디코드가 항등" "$ok_all" 1
  n=$(printf '%s\n' "$all" | grep -c -v '^$')
  folded=$(printf '%s\n' "$all" | grep -v '^$' | tr 'A-Z' 'a-z' | sort -u | grep -c '')
  check "대소문자를 접어도 인코딩이 단사" "$folded" "$n"
  check "S1 과 s1 은 다른 이름" "$(route__key r1 S1) $(route__key r1 s1)" "r1+%531 r1+s1"
  rc=0; route__key "" S1 >/dev/null || rc=$?
  check "빈 run_id 키는 거부" "$rc" 2
}
( tr_enc_case )

d=$(tnew dotfile)
mkdir -p "$d"
printf 'garbage' > "$d/.r1+%531.lease.tmp.999"
expect "점 파일 임시 이름은 목록에 오르지 않는다" "$(tr_table_json "$d")" '.state == "absent" and (.corrupt | length) == 0'
live_lease "$d" r2 S1 a
expect "점 파일 임시 이름이 있어도 표는 유효" "$(tr_table_json "$d")" '.state == "valid" and (.items | length) == 1'

# 락.
d=$(tnew lock-busy)
mkdir -p "$d/.lock"
printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$d/.lock/owner"
tr_age "$d/.lock" 978307200
SECONDS=0
out=$(txn "$d" '.')
el=$SECONDS
expect "살아 있는 락 소유자 → 제한 대기 뒤 WAIT lease-lock-busy" "$out" '.verdict == "WAIT" and .reason == "lease-lock-busy"'
if [ "$el" -ge 4 ]; then ok "락 대기는 예산만큼 기다린다"; else bad "락 대기는 예산만큼 기다린다" "${el}초"; fi
check "오래됐어도 살아 있는 소유자의 락은 깨지 않는다" "$(sed -n 1p "$d/.lock/owner")" "$TR_HOLDER"
expect "교대의 락 대기 초과는 좌석 폴백" "$(txn "$d" 'REQ({kind: "shift", lineage: "shift#1"})')" '.verdict == "GRANT" and .basis == "shift-seat-fallback"'
d=$(tnew lock-dead)
mkdir -p "$d/.lock"
printf '%s\n%s\n' "$TR_DEAD" "$TR_DEAD_FP" > "$d/.lock/owner"
out=$(txn "$d" '.')
expect "죽은 소유자의 락은 mtime 과 무관하게 깬다" "$out" '.verdict == "GRANT"'
check "거래가 끝난 뒤 락이 없다" "$([ -e "$d/.lock" ] && printf 있음 || printf 없음)" "없음"
tr_lock_break_case() {
  . "$TR_ORCH/liveness.sh"
  . "$TR_ROUTE"
  local d="$T/lock-orphan" rc
  mkdir -p "$d/.lock"
  tr_age "$d/.lock" "$(( $(date -u +%s) - 30 ))"
  rc=0; route__lock_try_break "$d/.lock" || rc=$?
  check "기록 없는 락은 경계 앞에서 깨지 않는다" "$rc:$([ -e "$d/.lock" ] && printf 있음)" "1:있음"
  tr_age "$d/.lock" "$(( $(date -u +%s) - 120 ))"
  rc=0; route__lock_try_break "$d/.lock" || rc=$?
  check "기록 없는 락은 경계 뒤에 깬다" "$rc:$([ -e "$d/.lock" ] && printf 있음 || printf 없음)" "0:없음"
  mkdir -p "$d/.lock"
  printf '%s\n%s\n' "$TR_DEAD" "$TR_DEAD_FP" > "$d/.lock/owner"
  rc=0; route__lock_try_break "$d/.lock" || rc=$?
  check "새 mtime 이어도 죽은 소유자의 락은 깬다" "$rc:$([ -e "$d/.lock" ] && printf 있음 || printf 없음)" "0:없음"
}
( tr_lock_break_case )

# 거래 프로세스가 자기 pid 로 락을 쥔다.
d=$(tnew owner)
S="$WORK/sync-owner"
mkdir -p "$S"
out=$(ctx '.' | env TRH_LOCKED="cp \"\$1/.lock/owner\" '$S/owner'; printf '%s' \"\$\$\" > '$S/self'" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
check "락 소유자는 거래 프로세스" "$(sed -n 1p "$S/owner")" "$(cat "$S/self")"
if [ "$(sed -n 1p "$S/owner")" != "$$" ]; then ok "락 소유자는 부모가 아니다"; else bad "락 소유자는 부모가 아니다" "$$"; fi
check "거래가 끝난 뒤 락이 없다(소유자 확인)" "$([ -e "$d/.lock" ] && printf 있음 || printf 없음)" "없음"

# 강제 교차: 락을 건너뛴 두 거래. A 는 계보 S2, B 는 S1 이라 B 의 키가 낮다.
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({lineage: "S2"})' > "$WORK/ctx-A.json"
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({lineage: "S1"})' > "$WORK/ctx-B.json"
cross() {
  # cross <이름> <A 결정 뒤> <A 쓰기 뒤> <A 재검증 앞> <B 결정 뒤> <B 쓰기 뒤> <B 재검증 앞> [재검증 규칙] [문맥 A] [문맥 B]
  local n="$1" d S pa pb
  d=$(tnew "x-$n")
  S="$WORK/sync-$n"
  rm -rf "$S"
  mkdir -p "$S" "$d"
  if [ -n "${CROSS_SETUP:-}" ]; then eval "$CROSS_SETUP"; fi
  env TRH_NOLOCK=1 TRH_REVAL="${8:-}" TRH_DECIDED="${2//@S/$S}" TRH_WRITTEN="${3//@S/$S}" TRH_REVALIDATE="${4//@S/$S}" \
    bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" < "${9:-$WORK/ctx-A.json}" > "$S/A.out" 2>"$S/A.err" &
  pa=$!
  env TRH_NOLOCK=1 TRH_REVAL="${8:-}" TRH_DECIDED="${5//@S/$S}" TRH_WRITTEN="${6//@S/$S}" TRH_REVALIDATE="${7//@S/$S}" \
    bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" < "${10:-$WORK/ctx-B.json}" > "$S/B.out" 2>"$S/B.err" &
  pb=$!
  wait "$pa" "$pb"
  CROSS_DIR="$d"
  CROSS_S="$S"
  CROSS_LIVE=$(count_files "$d")
  CROSS_WAITS=$(cat "$S/A.out" "$S/B.out" | grep -c '"verdict":"WAIT"' || true)
  seen "$(cat "$S/A.out")"
  seen "$(cat "$S/B.out")"
}
cross i1 "touch @S/A.d; trh_e @S/B.d" "touch @S/A.w; trh_e @S/B.w" ":" \
         "touch @S/B.d; trh_e @S/A.w" "touch @S/B.w; trh_s @S/A.out" ":"
check "쓰기 → 상대 쓰기 → 재검증: 살아남는 임대 하나" "$CROSS_LIVE" 1
expect "먼저 재검증한 쪽이 자기를 철회한다" "$(cat "$CROSS_S/A.out")" '.verdict == "WAIT" and .reason == "lease-contention"'
cross i2 "touch @S/A.d; trh_e @S/B.d" ":" ":" "touch @S/B.d; trh_s @S/A.out" ":" ":"
check "쓰기·재검증 → 상대 쓰기·재검증: 살아남는 임대 하나" "$CROSS_LIVE" 1
cross i2t "touch @S/A.d; trh_e @S/B.d" ":" ":" "touch @S/B.d; trh_s @S/A.out" ":" ":" tiebreak
check "낮은 쪽이 남는 타이브레이크 변형은 둘을 남긴다" "$CROSS_LIVE" 2
cross i3 "touch @S/A.d; trh_e @S/B.d" "touch @S/A.w; trh_e @S/B.w" "touch @S/A.r; trh_e @S/B.r" \
         "touch @S/B.d; trh_e @S/A.d" "touch @S/B.w; trh_e @S/A.w" "touch @S/B.r; trh_e @S/A.r"
check "이중 보유의 서로 물러섬: 살아남는 임대 없음" "$CROSS_LIVE" 0
if [ "$CROSS_WAITS" -le 2 ]; then ok "물러섬은 한 번(WAIT 둘 이하)"; else bad "물러섬은 한 번(WAIT 둘 이하)" "$CROSS_WAITS"; fi
out=$(ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({lineage: "S3"})' | bash "$TR_ROUTE" lease-txn --table "$CROSS_DIR" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "물러선 다음 결정은 입장한다" "$out" '.verdict == "GRANT"'
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({lineage: "S2", event: "crash-retry"})' > "$WORK/ctx-A-retry.json"
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({lineage: "S1", event: "crash-retry"})' > "$WORK/ctx-B-retry.json"
CROSS_SETUP='dead_lease "$d" r1 S1 a; dead_lease "$d" r1 S2 a'
cross ri "touch @S/A.d; trh_e @S/B.d" "touch @S/A.w; trh_e @S/B.w" "touch @S/A.r; trh_e @S/B.r" \
         "touch @S/B.d; trh_e @S/A.d" "touch @S/B.w; trh_e @S/A.w" "touch @S/B.r; trh_e @S/A.r" "" \
         "$WORK/ctx-A-retry.json" "$WORK/ctx-B-retry.json"
if [ "$CROSS_LIVE" -le 1 ]; then ok "stale 자기 임대 위 재시도 재입장의 교차: 살아남는 임대 하나 이하"
else bad "stale 자기 임대 위 재시도 재입장의 교차: 살아남는 임대 하나 이하" "$CROSS_LIVE"; fi
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({lineage: "S2", event: "resume", bound_account: "a"})' > "$WORK/ctx-A-resume.json"
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({lineage: "S1", event: "resume", bound_account: "a"})' > "$WORK/ctx-B-resume.json"
cross rr "touch @S/A.d; trh_e @S/B.d" "touch @S/A.w; trh_e @S/B.w" ":" \
         "touch @S/B.d; trh_e @S/A.w" "touch @S/B.w; trh_s @S/A.out" ":" "" \
         "$WORK/ctx-A-resume.json" "$WORK/ctx-B-resume.json"
check "stale 자기 임대 위 재개 재입장의 교차: 살아남는 임대 하나" "$CROSS_LIVE" 1
CROSS_SETUP=""

# 재개·유지·hold 의 경합.
d=$(tnew r20-1)
out=$(txn "$d" 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({run_id: "r2"})')
expect "반납된 계보의 자리를 다른 런이 가져간다" "$out" '.verdict == "GRANT"'
out=$(txn "$d" 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({event: "resume", bound_account: "a"})')
expect "반납 뒤 재개는 입장 없이 부여되지 않는다" "$out" '.verdict == "WAIT" and .reason == "resume-bound-no-room"'

d=$(tnew r20-2)
H2=$(tr_spawn)
TR_PIDS="$TR_PIDS $H2"
H2_FP=$( . "$TR_ORCH/liveness.sh"; TZ=UTC0 cc_proc_fingerprint "$H2" )
put_lease "$d" r1 S1 grant a "$RES_JSON" "$H2" "$H2_FP"
S="$WORK/sync-r20"
mkdir -p "$S"
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({event: "resume"})' \
  | env TRH_DECIDED="kill $H2; touch '$S/A.d'; sleep 2" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" > "$S/A.out" 2>&1 &
pa=$!
wait_until test -e "$S/A.d" || bad "재개 거래가 판정 지점에 닿는다" "$S/A.d 가 생기지 않았다"
ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({run_id: "r2"})' \
  | bash "$TR_ROUTE" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" > "$S/B.out" 2>&1 &
pb=$!
wait "$pa" "$pb"
expect "마지막 보유자가 판정 도중 죽어도 재개는 같은 임계 구역에서 hold 한다" "$(cat "$S/A.out")" '.verdict == "GRANT" and .basis == "resume-bound"'
expect "그 사이 다른 런은 그 여유로 부여받지 못한다" "$(cat "$S/B.out")" '.verdict == "WAIT"'
expect "hold 뒤 임대의 보유자에 재개 프로세스가 든다" "$(cat "$d/$(tr_key r1 S1).lease")" "any(.holders[]; .pid == $TR_HOLDER)"

d=$(tnew r20-3)
dead_lease "$d" r1 S1 a
H3=$(tr_spawn)
TR_PIDS="$TR_PIDS $H3"
rc=0; bash "$TR_ROUTE" lease-hold "$d" r1 S1 n-r1-S1 "$H3" >/dev/null 2>&1 || rc=$?
check "stale 임대에 대한 hold 는 구별되는 rc 5" "$rc" 5
live_lease "$d" r1 S2 a
rc=0; bash "$TR_ROUTE" lease-hold "$d" r1 S2 wrong "$H3" >/dev/null 2>&1 || rc=$?
check "nonce 가 다른 hold 는 rc 1" "$rc" 1
rc=0; out=$(bash "$TR_ROUTE" lease-hold "$d" r1 S2 n-r1-S2 "$H3") || rc=$?
check "살아 있는 임대의 hold 는 rc 0" "$rc" 0
expect "hold 는 보유자를 더한다" "$out" '(.holders | length) == 2'

# hold 의 잠금 대기 예산. 입장 예산 1초·보유 예산 3초를 소싱 전에 readonly 로 둔
# 래퍼로, 살아 있는 소유자가 쥔 락을 경쟁자로 둔다.
WRAPH="$WORK/wrap-hold.sh"
cat > "$WRAPH" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
readonly ROUTE_LEASE_LOCK_WAIT_S=1 ROUTE_LEASE_HOLD_WAIT_S=3
. "$TRH_ORCH/liveness.sh"
. "$TRH_ORCH/route.sh" 2>/dev/null
case "${1:-}" in
  hold-wait-s) route_lease_hold_wait_s; exit 0 ;;
esac
route__main "$@"
EOF
check "래퍼의 보유 예산은 readonly 로 둔 값이다" "$(bash "$WRAPH" hold-wait-s)" 3
d=$(tnew hold-budget)
live_lease "$d" r1 S1 a
mkdir -p "$d/.lock"
printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$d/.lock/owner"
rc=0; bash "$WRAPH" lease-hold "$d" r1 S1 n-r1-S1 "$H3" >/dev/null 2>&1 || rc=$?
check "(가) 입장 예산보다 길게 쥔 락 — 예산 인자 없는 hold 는 rc 3" "$rc" 3
# 락은 배경이 잠시 뒤 푼다. hold 의 예산은 공용 기다림 상한의 열 배라, 예산이 모자라
# 끝나는 일 없이 락이 풀리면 곧 끝나야 하고, 끝나지 않는 회귀는 상한에서 드러난다.
( sleep 1; rm -rf "$d/.lock" ) &
pl=$!
tr_bg_call /dev/null /dev/null bash "$WRAPH" lease-hold "$d" r1 S1 n-r1-S1 "$H3" 1200
wait "$pl"
check "(가) 보유 예산보다 짧게 쥔 락 — 긴 예산 hold 는 rc 0" "$TR_BG_RC" 0
expect "(가) 긴 예산 hold 가 보유자를 더한다" "$(cat "$d/$(tr_key r1 S1).lease")" "any(.holders[]; .pid == $H3)"
mkdir -p "$d/.lock"
printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$d/.lock/owner"
SECONDS=0
rc=0; bash "$WRAPH" lease-hold "$d" r1 S1 n-r1-S1 "$H3" 2 >/dev/null 2>&1 || rc=$?
el=$SECONDS
check "(나) 보유 예산보다 오래 쥔 락 — 긴 예산 hold 도 rc 3" "$rc" 3
if [ "$el" -ge 2 ]; then ok "(나) 긴 예산 hold 는 그 예산만큼 기다린다"; else bad "(나) 긴 예산 hold 는 그 예산만큼 기다린다" "${el}초"; fi
check "(나) 살아 있는 소유자의 락은 그대로" "$(sed -n 1p "$d/.lock/owner")" "$TR_HOLDER"
rm -rf "$d/.lock"
for a in 0 -1 x 1.5 ''; do
  rc=0; bash "$TR_ROUTE" lease-hold "$d" r1 S1 n-r1-S1 "$H3" "$a" >/dev/null 2>&1 || rc=$?
  check "(마) hold 예산 인자 '$a' 는 rc 2" "$rc" 2
done
rc=0; bash "$TR_ROUTE" lease-hold "$d" r1 S1 n-r1-S1 "$H3" 1 extra >/dev/null 2>&1 || rc=$?
check "(마) hold 인자가 일곱이면 rc 2" "$rc" 2

# lease-has-holder — 잠금 없는 보유 확인.
d=$(tnew has-holder)
live_lease "$d" r1 S1 a
mkdir -p "$d/.lock"
printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$d/.lock/owner"
rc=0; bash "$TR_ROUTE" lease-has-holder "$d" r1 S1 n-r1-S1 "$TR_HOLDER" || rc=$?
check "(다) 보유자이면 락이 바빠도 rc 0" "$rc" 0
rm -rf "$d/.lock"
rc=0; bash "$TR_ROUTE" lease-has-holder "$d" r1 S1 other "$TR_HOLDER" || rc=$?
check "(다) nonce 가 다르면 rc 1" "$rc" 1
rc=0; bash "$TR_ROUTE" lease-has-holder "$d" r1 S1 n-r1-S1 "$H3" || rc=$?
check "(다) 보유자 목록에 없는 pid 는 rc 1" "$rc" 1
put_lease "$d" r1 S2 grant a "$RES_JSON" "$TR_HOLDER" "not-the-fingerprint"
rc=0; bash "$TR_ROUTE" lease-has-holder "$d" r1 S2 n-r1-S2 "$TR_HOLDER" || rc=$?
check "(다) 기록된 지문이 지금 지문과 다르면 rc 1" "$rc" 1
rc=0; bash "$TR_ROUTE" lease-has-holder "$d" r1 S9 n-r1-S9 "$TR_HOLDER" || rc=$?
check "(다) 임대 파일이 없으면 rc 1" "$rc" 1
rc=0; bash "$TR_ROUTE" lease-has-holder "$d" r1 S1 n-r1-S1 || rc=$?
check "(다) 인자가 모자라면 rc 2" "$rc" 2
rc=0; bash "$TR_ROUTE" lease-has-holder "$d" r1 S1 n-r1-S1 x || rc=$?
check "(다) pid 가 수가 아니면 rc 2" "$rc" 2

# lease-sweep-done — 끝난 런 훑기의 nonce 비교 삭제.
d=$(tnew sweep-done)
dead_lease "$d" r1 S1 a
dead_lease "$d" r1 S2 a
k1=$(tr_key r1 S1); k2=$(tr_key r1 S2)
rc=0; bash "$TR_ROUTE" lease-sweep-done "$d" "$k1" n-r1-S1 "$k2" stale-nonce || rc=$?
check "(라) 훑기 동사 rc 0" "$rc" 0
check "(라) nonce 가 그대로인 짝은 지워진다" "$([ -e "$d/$k1.lease" ] && printf 있음 || printf 없음)" "없음"
check "(라) 다른 nonce 로 바뀐 기록은 남는다" "$([ -e "$d/$k2.lease" ] && printf 있음 || printf 없음)" "있음"
mkdir -p "$d/.lock"
printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$d/.lock/owner"
# 대기 예산을 1200초로 둔 래퍼라, 락을 기다리는 회귀는 공용 기다림의 상한에 걸린다.
tr_bg_call "$WORK/sweep-busy.out" "$WORK/sweep-busy.err" bash "$TR_WRAPL" lease-sweep-done "$d" "$k2" n-r1-S2
rc=$TR_BG_RC
check "(라) 락이 바쁘면 rc 3" "$rc" 3
check "(라) 락이 바쁘면 아무것도 지우지 않는다" "$([ -e "$d/$k2.lease" ] && printf 있음 || printf 없음)" "있음"
if [ "$rc" != 상한 ]; then ok "(라) 훑기는 락을 기다리지 않는다"; else bad "(라) 훑기는 락을 기다리지 않는다" "공용 기다림의 상한 안에 끝나지 않았다"; fi
rm -rf "$d/.lock"
rc=0; bash "$TR_ROUTE" lease-sweep-done "$d" || rc=$?
check "(라) 짝이 없으면 rc 2" "$rc" 2
rc=0; bash "$TR_ROUTE" lease-sweep-done "$d" "$k2" n-r1-S2 "$k1" || rc=$?
check "(라) 짝이 홀수면 rc 2" "$rc" 2
rc=0; bash "$TR_ROUTE" lease-sweep-done "$d" "../$k2" n-r1-S2 || rc=$?
check "(라) 키에 / 가 있으면 rc 2" "$rc" 2
rc=0; bash "$TR_ROUTE" lease-sweep-done "$T/sweep-absent" "$k2" n-r1-S2 || rc=$?
check "(라) 표가 없으면 rc 0" "$rc" 0

d=$(tnew r20-4)
live_lease "$d" r1 S1 a
out=$(txn "$d" 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({event: "crash-retry"})')
expect "살아 있는 임대의 crash-retry 는 같은 예약" "$out" ".verdict == \"GRANT\" and .basis == \"sticky\" and .reservation_bp.seven_day == $TR7"
leases=$(tr_table_json "$d")
out=$(ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)]) | REQ({run_id: "r5"})' | jq -c --argjson l "$leases" '.leases = $l' | bash "$TR_ROUTE" classify)
expect "유지는 Σ 에 자기를 한 번만 센다" "$out" ".groups[0].sigma.seven_day == $TR7 and .groups[0].count == 1"

# 임대 쓰기 뒤 차용 재판독.
LB="$WORK/lb"
mkdir -p "$LB"
lb_rec() {
  # lb_rec <파일> <state> <기증자 id> [기증자 config_dir] — 좌석 /seat 의 차용 기록을 쓴다.
  mkdir -p "${1%/*}"
  jq -cn --arg st "$2" --arg id "$3" --arg dir "${4:-/h/.claude-$3}" \
    '{schema: "cc-lane-borrow v1", state: $st, lane_config_dir: "/seat", donor: {id: $id, config_dir: $dir}}' > "$1"
}
lb_rec "$LB/intent-a.json" intent a
lb_rec "$LB/intent-b.json" intent b
lb_rec "$LB/id-a.json" intent a /elsewhere
lb_rec "$LB/dir-a.json" intent zz /h/.claude-a
printf '{' > "$LB/broken.json"
lb_bp() { rm -rf "$LB/$1"; mkdir -p "$LB/$1"; printf '%s' "$LB/$1/borrow.json"; }
# lbx <표> <기록 경로> <문맥 필터> <TRH_WRITTEN 조각> [환경 할당…] — 래퍼로 거래를 돌린다.
# 보유자는 LBH, 없으면 TR_HOLDER 다.
lbx() {
  local t="$1" bp="$2" f="$3" w="$4"
  shift 4
  ctx "$f | .borrow_path = \"$bp\"" | env TRH_WRITTEN="$w" "$@" bash "$WRAP" lease-txn --table "$t" --now "$NOW" --boot-epoch "" --holder "${LBH:-$TR_HOLDER}"
}
K1="$(tr_key r1 S1).lease"
H4=$(tr_spawn)
TR_PIDS="$TR_PIDS $H4"
WAITC='.verdict == "WAIT" and .reason == "lease-contention"'

d=$(tnew bp-missing)
mkdir -p "$d"
rc=0; ctx 'del(.borrow_path)' | bash "$TR_ROUTE" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" >/dev/null 2>&1 || rc=$?
check "borrow_path 키 없음(표 있음) → rc 2, 임대 없음" "$rc:$(count_files "$d")" "2:0"
i=0
for f in 'del(.borrow_path)' '.borrow_path = "rel/borrow.json"' '.borrow_path = 5'; do
  i=$((i + 1))
  d=$(tnew "bp-bad-$i")
  rc=0; ctx "$f" | bash "$TR_ROUTE" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" >/dev/null 2>&1 || rc=$?
  check "문맥 경로 계약 위반 $f(표 부재) → rc 2, 표를 만들지 않는다" "$rc:$([ -e "$d" ] && printf 있음 || printf 없음)" "2:없음"
done
d=$(tnew bp-null)
out=$(txn "$d" '.borrow_path = null')
expect "경로 null 의 새 배치 → PARK borrow-record-corrupt" "$out" '.verdict == "PARK" and .reason == "borrow-record-corrupt"'
check "경로 null 의 새 배치는 임대를 남기지 않는다" "$(count_files "$d")" 0
d=$(tnew bp-null-hold)
live_lease "$d" r1 S1 a
out=$(txn "$d" '.borrow_path = null | REQ({nonce: "n-r1-S1"})')
expect "경로 null 의 nonce 같은 멱등 보유 → GRANT" "$out" '.verdict == "GRANT" and .nonce == "n-r1-S1"'
check "경로 null 의 멱등 보유는 임대를 유지한다" "$(count_files "$d")" 1

d=$(tnew bd-dekker)
BP=$(lb_bp dekker)
out=$(lbx "$d" "$BP" '.' "cp '$LB/intent-a.json' '$BP'")
expect "Dekker: 쓴 계정을 지명하는 intent → WAIT lease-contention" "$out" "$WAITC"
check "Dekker: 임대가 남지 않는다" "$(count_files "$d")" 0
BP=$(lb_bp dekker)
out=$(lbx "$d" "$BP" 'REQ({kind: "shift", lineage: "shift#1"})' "cp '$LB/intent-a.json' '$BP'")
expect "Dekker 의 교대는 새 표시의 좌석" "$out" '.basis == "shift-seat-fallback" and .borrow == {state: "intent", donor: "a"}'
check "Dekker 의 교대도 임대를 남기지 않는다" "$(count_files "$d")" 0
for rec in id-a dir-a; do
  d=$(tnew "bd-$rec")
  BP=$(lb_bp "$rec")
  out=$(lbx "$d" "$BP" '.' "cp '$LB/$rec.json' '$BP'")
  expect "재판독 적중 갈래 $rec → WAIT lease-contention" "$out" "$WAITC"
  check "재판독 적중 갈래 $rec → 임대 없음" "$(count_files "$d")" 0
done
d=$(tnew bd-other)
BP=$(lb_bp other)
out=$(lbx "$d" "$BP" '.' "cp '$LB/intent-b.json' '$BP'")
expect "다른 계정을 지명하는 intent 는 부여를 막지 않는다" "$out" '.verdict == "GRANT" and .account == "a"'
check "다른 계정 지명 뒤 임대 유지" "$(count_files "$d")" 1
d=$(tnew bd-stale)
BP=$(lb_bp stale)
lb_rec "$BP" borrowed a
out=$(lbx "$d" "$BP" '.borrow = {state: "none"}' ":")
expect "낡은 문맥(none)과 디스크의 borrowed → 되돌림" "$out" "$WAITC"
check "낡은 문맥의 되돌림 뒤 임대 없음" "$(count_files "$d")" 0
d=$(tnew bd-chain)
BP=$(lb_bp chain)
lb_rec "$BP" borrowed a
out=$(lbx "$d" "$BP" '.borrow = BRW("borrowed"; "u3"; "/h/.claude-u3")' ":")
expect "문맥 기증자 u3, 디스크 기증자 a 의 체인 → 되돌림" "$out" "$WAITC"
check "체인의 되돌림 뒤 임대 없음" "$(count_files "$d")" 0
d=$(tnew bd-corrupt)
BP=$(lb_bp corrupt)
out=$(lbx "$d" "$BP" '.' "cp '$LB/broken.json' '$BP'")
expect "새 배치의 손상 재판독 → PARK borrow-record-corrupt" "$out" '.verdict == "PARK" and .reason == "borrow-record-corrupt"'
check "새 배치의 손상 재판독 뒤 임대 없음" "$(count_files "$d")" 0
BP=$(lb_bp corrupt)
out=$(lbx "$d" "$BP" 'REQ({kind: "shift", lineage: "shift#1"})' "cp '$LB/broken.json' '$BP'")
expect "손상 재판독의 교대는 손상 표시 좌석" "$out" '.basis == "shift-seat-fallback" and .borrow == {state: "corrupt", donor: null}'
for f in '.' 'REQ({event: "crash-retry"})'; do
  d=$(tnew bd-corrupt-cont)
  live_lease "$d" r1 S1 a
  BP=$(lb_bp corrupt-cont)
  out=$(lbx "$d" "$BP" "$f" "cp '$LB/broken.json' '$BP'")
  expect "이어 가는 쓰기 $f 는 손상 재판독에서도 진행" "$out" '.verdict == "GRANT" and .account == "a" and .nonce == "n-r1-S1"'
  check "이어 가는 쓰기 $f 뒤 임대 유지" "$(count_files "$d")" 1
done

# 복원. 파일 비교는 cmp 다.
d=$(tnew bd-hold)
live_lease "$d" r1 S1 a
cp "$d/$K1" "$LB/hold.before"
BP=$(lb_bp hold)
out=$(LBH=$H4 lbx "$d" "$BP" 'REQ({event: "crash-retry"})' "cp '$LB/intent-a.json' '$BP'")
expect "보유 적중·이전 보유자 살아 있음 → WAIT lease-contention" "$out" "$WAITC"
rc=0; cmp -s "$LB/hold.before" "$d/$K1" || rc=$?
check "보유 적중 뒤 임대 파일은 트랜잭션 전 사본과 cmp 같다" "$rc" 0
expect "복원된 임대는 이전 보유자와 이전 nonce 만 지닌다" "$(cat "$d/$K1")" ".nonce == \"n-r1-S1\" and [.holders[].pid] == [$TR_HOLDER]"
d=$(tnew bd-die)
H5=$(tr_spawn)
TR_PIDS="$TR_PIDS $H5"
H5_FP=$( . "$TR_ORCH/liveness.sh"; TZ=UTC0 cc_proc_fingerprint "$H5" )
put_lease "$d" r1 S1 grant a "$RES_JSON" "$H5" "$H5_FP"
BP=$(lb_bp die)
out=$(ctx "REQ({event: \"resume\"}) | .borrow_path = \"$BP\"" \
  | env TRH_DECIDED="kill $H5; cp '$LB/intent-a.json' '$BP'" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "보유 중 보유자가 죽어도 적중이면 WAIT lease-contention" "$out" "$WAITC"
expect "복원된 기록은 죽은 보유자만 지니고 요청 보유자가 없다" "$(cat "$d/$K1")" "[.holders[].pid] == [$H5]"
d=$(tnew bd-window)
live_lease "$d" r1 S1 a
cp "$d/$K1" "$LB/window.before"
BP=$(lb_bp window)
lb_rec "$BP" intent a
for f in 'REQ({nonce: "n-r1-S1"})' 'REQ({event: "crash-retry"})' 'REQ({event: "resume"})'; do
  out=$(LBH=$H4 lbx "$d" "$BP" ".borrow = BRW(\"intent\"; \"a\"; \"/h/.claude-a\") | $f" ":")
  expect "intent 창의 이어 가기 $f → WAIT lease-contention" "$out" "$WAITC"
  rc=0; cmp -s "$LB/window.before" "$d/$K1" || rc=$?
  check "intent 창의 이어 가기 $f 뒤 임대 파일이 사본과 cmp 같다" "$rc" 0
done
d=$(tnew bd-cover)
live_lease "$d" r1 S1 a
cp "$d/$K1" "$LB/cover.before"
BP=$(lb_bp cover)
out=$(lbx "$d" "$BP" 'REQ({event: "limit-reclaim"})' "cp '$LB/intent-b.json' '$BP'")
expect "살아 있는 자기 임대를 덮은 재부여의 적중 → WAIT lease-contention" "$out" "$WAITC"
rc=0; cmp -s "$LB/cover.before" "$d/$K1" || rc=$?
check "덮은 재부여의 되돌림은 이전 계정의 기록을 cmp 같게 되쓴다" "$rc" 0
# 복원 실패: 복원의 임시 파일 자리를 디렉터리로 막는다. 훅은 거래 셸 안에서 eval 되어 $$ 가 같다.
d=$(tnew bd-undo-fail)
live_lease "$d" r1 S1 a
BP=$(lb_bp undo-fail)
rc=0
out=$(LBH=$H4 lbx "$d" "$BP" 'REQ({event: "crash-retry"})' "cp '$LB/intent-a.json' '$BP'; mkdir \"\$1/.$K1.tmp.\$\$\"") || rc=$?
check "복원 실패 → rc 4, 빈 출력" "$rc:$out" "4:"
expect "복원 실패 뒤 파일은 방금 쓴 기록(요청 보유자 포함)" "$(cat "$d/$K1")" "any(.holders[]; .pid == $H4)"
out=$(txn "$d" 'REQ({event: "crash-retry"})')
expect "복원 실패 뒤 다음 거래는 잠금 바쁨이 아니다" "$out" '.reason != "lease-lock-busy"'
find "$d" -name ".$K1.tmp.*" -type d -exec rm -rf {} +
# 우선순위: 손상 판정과 적중 되돌림은 재검증보다 앞선다.
d=$(tnew bd-prio-c)
BP=$(lb_bp prio-c)
out=$(lbx "$d" "$BP" '.' "cp '$LB/broken.json' '$BP'" TRH_REVAL=fail)
expect "재검증 실패 강제 + 새 배치의 손상 → PARK borrow-record-corrupt" "$out" '.verdict == "PARK" and .reason == "borrow-record-corrupt"'
d=$(tnew bd-prio-h)
live_lease "$d" r1 S1 a
cp "$d/$K1" "$LB/prio.before"
BP=$(lb_bp prio-h)
out=$(lbx "$d" "$BP" '.' "cp '$LB/intent-a.json' '$BP'" TRH_REVAL=fail)
expect "재검증 실패 강제 + nonce 없는 멱등 재부여의 적중 → WAIT lease-contention" "$out" "$WAITC"
rc=0; cmp -s "$LB/prio.before" "$d/$K1" || rc=$?
check "적중이 재검증보다 앞서 살아 있는 자기 임대가 cmp 같게 남는다" "$rc" 0
# 차용이 없을 때 nonce 없는 멱등 재부여의 강제 재검증 실패는 nonce 로 지운다.
d=$(tnew bd-reval)
live_lease "$d" r1 S1 a
out=$(ctx '.' | env TRH_REVAL=fail bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "nonce 없는 멱등 재부여의 강제 재검증 실패 → WAIT lease-contention" "$out" "$WAITC"
check "그 실패는 호출자의 살아 있는 임대를 지운다" "$(count_files "$d")" 0
# 문맥 경로 우선: 거래 프로세스는 자기 환경으로 경로를 다시 계산하지 않는다.
lb_rec "$LB/envstate/cc-lane/borrow.json" intent a
d=$(tnew bd-ctxpath)
out=$(ctx '.' | env XDG_STATE_HOME="$LB/envstate" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "환경의 상태 루트에 기록이 있어도 문맥 경로가 부재면 GRANT" "$out" '.verdict == "GRANT" and .account == "a"'
d=$(tnew bd-ctxpath2)
out=$(ctx ".borrow_path = \"$LB/envstate/cc-lane/borrow.json\"" | env XDG_STATE_HOME="$LB/nowhere" bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "환경의 상태 루트가 비어 있어도 문맥 경로의 intent 를 본다" "$out" "$WAITC"

# 실패 경로.
if [ "$(id -u)" = "0" ]; then
  ok "쓰기 실패 경로(root 는 권한을 우회하므로 생략)"
  ok "나열할 수 없는 표(root 는 권한을 우회하므로 생략)"
else
  d=$(tnew wfail)
  mkdir -p "$d"
  rc=0
  out=$(ctx '.' | env TRH_LOCKED='chmod 555 "$1"' bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER" 2>/dev/null) || rc=$?
  chmod 755 "$d"
  check "임시 파일 쓰기 실패 → 오류 rc 와 빈 출력" "$rc:$out" "4:"
  check "쓰기 실패 뒤 임시 파일이 남지 않는다" "$(ls -A "$d" | grep -c 'tmp' || true)" 0
  check "쓰기 실패 뒤 임대가 없다" "$(count_files "$d")" 0
  # 쓸 수 없는 표에서는 락 디렉터리 자체를 지우지 못해 소유자 기록 없는 락이 남을
  # 수 있다. 그 락은 고아 경계를 넘기면 다음 거래가 깬다.
  check "쓰기 실패 뒤 락에 소유자 기록이 남지 않는다" "$([ -e "$d/.lock/owner" ] && printf 있음 || printf 없음)" "없음"
  if [ -d "$d/.lock" ]; then tr_age "$d/.lock" 978307200; fi
  expect "쓰기 실패가 남긴 락은 고아 경계 뒤 다음 거래가 깬다" "$(txn "$d" '.')" '.verdict == "GRANT"'
  d=$(tnew nolockdir)
  live_lease "$d" r1 S1 a
  chmod 555 "$d"
  # 대기 예산을 1200초로 둔 래퍼라, 락 만들기를 되풀이하는 회귀는 공용 기다림의 상한에 걸린다.
  tr_bg_call "$WORK/nolockdir.out" /dev/null bash "$TR_WRAPL" lease-release "$d" r1 S1 n-r1-S1
  rc=$TR_BG_RC
  chmod 755 "$d"
  check "락을 만들 수 없는 표 → 곧바로 rc 4" "$rc" 4
  if [ "$rc" != 상한 ]; then ok "락을 만들 수 없는 표에서 헛돌지 않는다"; else bad "락을 만들 수 없는 표에서 헛돌지 않는다" "공용 기다림의 상한 안에 끝나지 않았다"; fi
  d=$(tnew unlistable)
  live_lease "$d" r2 S1 b
  chmod 300 "$d"
  out=$(txn "$d" '.')
  chmod 755 "$d"
  expect "나열할 수 없는 표 → PARK lease-table-corrupt" "$out" '.verdict == "PARK" and .reason == "lease-table-corrupt"'
fi
d=$(tnew vanish)
live_lease "$d" r2 S5 a
out=$(ctx 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.6)])' | env TRH_LISTED='rm -f "$1"/r2+*.lease' bash "$WRAP" lease-txn --table "$d" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER")
expect "목록과 판독 사이에 사라진 파일은 반납이고 깨짐이 아니다" "$out" '.verdict == "GRANT"'

# 지문의 TZ 고정과 두 진입 형태.
tr_fp_case() {
  . "$TR_ORCH/liveness.sh"
  . "$TR_ROUTE"
  local fu fs rec rc ru rs rec2 dd
  fu=$(TZ=UTC route__fp "$TR_HOLDER")
  fs=$(TZ=Asia/Seoul route__fp "$TR_HOLDER")
  check "route__fp 는 TZ 와 무관하다" "$fu" "$fs"
  rc=0; TZ=Asia/Seoul route__alive "$TR_HOLDER" "$fu" || rc=$?
  check "UTC 에서 잡은 보유자를 서울 판정자가 산다고 본다" "$rc" 0
  ru=$(TZ=UTC cc_proc_fingerprint "$TR_HOLDER")
  rs=$(TZ=Asia/Seoul cc_proc_fingerprint "$TR_HOLDER")
  if [ "$ru" != "$rs" ]; then ok "고정하지 않은 지문은 TZ 에 따라 어긋난다"; else bad "고정하지 않은 지문은 TZ 에 따라 어긋난다" "$ru"; fi
  dd="$T/fp"
  rec2=$(bash "$TR_ROUTE" lease-wait-put --table "$dd" --now "$NOW" --run-id r9 --lineage fp --account a --config-dir /h/.claude-a --holder "$TR_HOLDER")
  check "프로세스 안과 단독 서브커맨드의 지문이 같다" "$(printf '%s' "$rec2" | jq -r '.holders[0].fp')" "$fu"
}
( tr_fp_case )

# 활성 경로의 거래도 락을 남기지 않는다(명령 치환 안의 route_resolve).
tr_active_lock_case() {
  local x
  export RUN_DIR="$WORK/active/run" RUN_PACE_ROOT="$WORK/active/pace"
  mkdir -p "$RUN_DIR"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  x=$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)
  expect "명령 치환 안의 활성 경로 부여" "$x" '.verdict == "GRANT"'
  check "명령 치환 안의 활성 경로 뒤 락이 없다" "$([ -e "$RUN_PACE_ROOT/leases/.lock" ] && printf 있음 || printf 없음)" "없음"
}
tr_in_run "$TR_RUN_SH" tr_active_lock_case

# ===========================================================================
# 관측 로그. `lease-txn` 이 GRANT·WAIT 봉투를 낼 때 표의 형제 `observe/route.jsonl`
# 에 남기는 한 줄. 모양은 cc-lane 과 나눠 쓰는 계약 픽스처와 키 순서까지 같아야
# 한다. 단언은 `check` 로만 쓴다 — 관측 줄의 `verdict` 를 부류 포괄에 섞지 않는다.
# ===========================================================================
FXO="$repo_root/tests/fixtures/route-usage-contract/route-observe.jsonl"
OB="$WORK/ob"
# 한도와 락 대기를 미리 정한 래퍼. 같은 이름을 먼저 readonly 로 두면 route.sh 의
# 가드가 다시 선언하지 못하고 앞선 값이 남는다(그 오류는 소싱의 표준 오류로 버린다).
# 락 대기 예산은 기본이 공용 기다림 상한의 열 배라, 아무도 쥐지 않은 락을 예산이
# 모자라 놓치는 일이 없다. 잡힌 락을 놓는 단언은 TRO_LOCK=0 으로 한 번만 시도한다.
WRAPO="$WORK/wrap-observe.sh"
cat > "$WRAPO" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
readonly ROUTE_OBSERVE_MAX_BYTES="$TRO_MAX" ROUTE_OBSERVE_KEEP_S="$TRO_KEEP" ROUTE_LEASE_LOCK_WAIT_S="${TRO_LOCK:-1200}"
. "$TRH_ORCH/liveness.sh"
. "$TRH_ORCH/route.sh" 2>/dev/null
route__main "$@"
EOF
# obn <부모> — 관측 로그의 줄 수. 파일이 없으면 0.
obn() { if [ -f "$1/observe/route.jsonl" ]; then wc -l < "$1/observe/route.jsonl" | tr -d ' '; else printf 0; fi; }
# obtxn <부모> <문맥 필터> [래퍼 환경…] — 그 부모 아래 `leases` 표로 거래 하나.
obtxn() {
  local p="$1" f="$2"
  shift 2
  ctx "$f" | env "$@" bash "${OBW:-$TR_ROUTE}" lease-txn --table "$p/leases" --now "$NOW" --boot-epoch "" --holder "$TR_HOLDER"
}
# 주간 리셋이 한 시간 뒤인 계정 a 는 W7 이 0 보다 크고, 그래서 a 가 먼저 뽑힌다.
OBF='USE([UW("a"; W(0.1; $now + 3600); W(0.1; $now + 3600)), UA("b"; 0.1; 0.1)])'
OBWAIT='USE([UA("a"; 0.1; 1.2), UA("b"; 0.1; 1.2)])'
FXO1=$(sed -n 1p "$FXO")

check "관측 픽스처는 두 줄이다" "$(wc -l < "$FXO" | tr -d ' ')" 2
check "관측 픽스처 두 줄의 최상위 키 순서가 같다" "$(jq -c keys_unsorted "$FXO" | sort -u | wc -l | tr -d ' ')" 1
check "관측 픽스처의 groups 항목 키 순서" "$(jq -c '.groups[] | keys_unsorted' "$FXO" | sort -u)" \
  '["group","w7_bp","u7_bp","sigma7_bp","resets_at","rho7_bp_d","m7","five_hour_state"]'
check "관측 픽스처 두 줄의 그룹별 rho7_bp_d" "$(jq -c '[.groups[].rho7_bp_d]' "$FXO")" "$(printf '[6400,6400]\n[6400,null]')"
check "관측 픽스처의 m7 객체 키 순서" "$(jq -c '.groups[] | .m7 | select(. != null) | keys_unsorted' "$FXO" | sort -u)" \
  '["k_ppm","u5_bp","t5_s","p5"]'
check "관측 픽스처의 그룹별 five_hour_state" "$(jq -c '[.groups[].five_hour_state]' "$FXO")" \
  "$(printf '["unknown","known"]\n["unknown","unlimited"]')"

P="$OB/grant"
rc=0; out=$(obtxn "$P" "$OBF" 2>"$OB.grant.err") || rc=$?
check "관측: GRANT 거래는 rc 0 으로 a 를 그룹 acct:a 로 준다" "$rc/$(printf '%s' "$out" | jq -r '.verdict + " " + .account + " " + .group')" "0/GRANT a acct:a"
check "관측: GRANT 거래가 관측 줄 정확히 하나를 쓴다" "$(obn "$P")" 1
check "관측: 쓸 수 있는 실행은 표준 오류가 비어 있다" "$(cat "$OB.grant.err")" ""
line=$(cat "$P/observe/route.jsonl" 2>/dev/null)
check "관측: 줄의 최상위 키 순서가 픽스처 1행과 같다" "$(printf '%s' "$line" | jq -c keys_unsorted)" "$(printf '%s' "$FXO1" | jq -c keys_unsorted)"
check "관측: groups 항목 키 순서가 픽스처 1행과 같다" \
  "$(printf '%s' "$line" | jq -c '[.groups[] | keys_unsorted] | unique')" "$(printf '%s' "$FXO1" | jq -c '[.groups[] | keys_unsorted] | unique')"
check "관측: GRANT 줄의 요청·판정 필드" \
  "$(printf '%s' "$line" | jq -c '[.schema, .at, .run_id, .lineage, .event, .kind, .verdict, .basis, .op, .account, .group]')" \
  "[\"cc-cmds-route-observe v1\",$NOW,\"r1\",\"S1\",\"first\",\"implement\",\"GRANT\",\"first\",\"write\",\"a\",\"acct:a\"]"
check "관측: groups 는 모든 그룹을 group 순으로 담는다" "$(printf '%s' "$line" | jq -c '[.groups[].group]')" '["acct:a","acct:b"]'
check "관측: 판정된 그룹의 주간 값" "$(printf '%s' "$line" | jq -c '.groups[0] | [.u7_bp, .sigma7_bp, .resets_at]')" "[1000,0,$((NOW + 3600))]"
c=$(ctx "$OBF")
w7want=$(printf '%s' "$c" | bash "$TR_ROUTE" classify \
  | ( . "$TR_ROUTE"; jq -r --argjson c "$c" "$(route__jq_lib)"' .groups[] | select(.group == "acct:a") | rt_w7($c; .; rt_admit_core($c; .; null).cost)' ))
check "관측: 판정된 그룹의 w7_bp 는 같은 문맥의 rt_w7" "$(printf '%s' "$line" | jq -r '.groups[0].w7_bp')" "$w7want"
check "관측: 그 W7 은 0 보다 크다" "$( [ "${w7want:-0}" -gt 0 ] 2>/dev/null && printf 큼 || printf 아님)" "큼"
m7want=$(printf '%s' "$c" | bash "$TR_ROUTE" classify \
  | ( . "$TR_ROUTE"; jq -c --argjson c "$c" "$(route__jq_lib)"' .groups[] | select(.group == "acct:a") | rt_m7($c; .; rt_admit_core($c; .; null).cost)' ))
check "관측: 판정된 그룹의 m7 은 같은 문맥·같은 비용의 rt_m7" "$(printf '%s' "$line" | jq -c '.groups[0].m7')" "$m7want"
check "관측: 판정된 그룹의 five_hour_state" "$(printf '%s' "$line" | jq -r '.groups[0].five_hour_state')" "known"
rhowant=$( ( . "$TR_ROUTE"; jq -n -r --argjson c "$c" --argjson m "$m7want" "$(route__jq_lib)"' rt_rho7_bp_d($c; $m)' ))
check "관측: 판정된 그룹의 rho7_bp_d 는 그 m7 으로 셈한 rt_rho7_bp_d" "$(printf '%s' "$line" | jq -r '.groups[0].rho7_bp_d')" "$rhowant"
check "관측: 그 ρ7 은 0 보다 크다" "$( [ "${rhowant:-0}" -gt 0 ] 2>/dev/null && printf 큼 || printf 아님)" "큼"
# ρ7 은 m7 의 k_ppm × 48000 / 1000000 의 반올림이고, m7 이 null 이면 null 이다.
rho_of() { ( . "$TR_ROUTE"; jq -n -r --argjson c "$c" "$(route__jq_lib)"" rt_rho7_bp_d(\$c; $1)" ); }
check "관측: m7 이 null 이면 rho7_bp_d 는 null" "$(rho_of 'null')" "null"
check "관측: k_ppm 133334 의 rho7_bp_d 는 6400" "$(rho_of '{k_ppm: 133334, u5_bp: null, t5_s: null, p5: 0}')" "6400"

# 주간 창이 known 이 아닌 계정 b 를 둔 문맥. a 는 OBF 와 같다.
OBU='USE([UW("a"; W(0.1; $now + 3600); W(0.1; $now + 3600)), UW("b"; W(0.1; $now + 3600); null)])'
P="$OB/unknown7"
rc=0; out=$(obtxn "$P" "$OBU" 2>/dev/null) || rc=$?
check "관측: 주간 창 미상 계정을 둔 GRANT 거래는 a 를 acct:a 로 준다" "$rc/$(printf '%s' "$out" | jq -r '.verdict + " " + .account + " " + .group')" "0/GRANT a acct:a"
line=$(cat "$P/observe/route.jsonl" 2>/dev/null)
check "관측: 주간 창이 known 이 아닌 그룹도 rho7_bp_d 는 양의 정수" \
  "$(printf '%s' "$line" | jq -r '.groups[] | select(.group == "acct:b") | [(.u7_bp == null), ((.rho7_bp_d | type) == "number" and .rho7_bp_d > 0 and .rho7_bp_d == (.rho7_bp_d | floor))] | map(tostring) | join(" ")')" "true true"
# 리셋권 없이 W7 이 양수인 그룹에서 r7 − W7 은 줄의 m7 으로 다시 셈한 k × X5(t) 와
# 반올림 오차 1 안에서 같다. X5 는 줄의 at·resets_at·m7 만으로 셈한다.
check "관측: acct:a 의 r7 − W7 과 m7 으로 셈한 k × X5(t) 가 반올림 오차 안에서 같다" \
  "$(printf '%s' "$line" | jq -r '.at as $at | .groups[] | select(.group == "acct:a")
     | (.resets_at - $at) as $t | .m7 as $m
     | (if $m.u5_bp == null then 10000 * (1 + (($t / 18000) | ceil))
        elif $m.t5_s <= 0 then 10000 * (($t / 18000) | ceil)
        else (10000 - $m.u5_bp) + 10000 * ((([0, $t - $m.t5_s] | max) / 18000) | ceil) end
        + 10000 * $m.p5) as $x5
     | (((10000 - .u7_bp - .sigma7_bp - .w7_bp) - $x5 * $m.k_ppm / 1000000) | fabs) <= 1')" "true"
check "관측: 그 교차 단언의 W7 은 0 보다 크다" "$(printf '%s' "$line" | jq -r '.groups[] | select(.group == "acct:a") | .w7_bp > 0')" "true"

# 5시간 값이 없는 계정 b 를 둔 문맥. 주간 창은 known 이고 한 시간 뒤 리셋이라 5시간
# 상한을 전제하면 W7 이 양수일 자리지만, 형태 추정이 그 그룹을 5시간 한도 없음으로
# 판정하므로 W7 은 0, ρ7·m7 은 null 이다. 입장 판정도 같은 rt_w7 을 부른다.
OBN='USE([UW("a"; W(0.1; $now + 3600); W(0.1; $now + 3600)), UW("b"; null; W(0.1; $now + 3600))])'
P="$OB/unlimited5"
rc=0; out=$(obtxn "$P" "$OBN" 2>/dev/null) || rc=$?
check "관측: 5시간 한도 없음 계정을 둔 GRANT 거래는 a 를 acct:a 로 준다" "$rc/$(printf '%s' "$out" | jq -r '.verdict + " " + .account + " " + .group')" "0/GRANT a acct:a"
line=$(cat "$P/observe/route.jsonl" 2>/dev/null)
check "관측: 5시간 한도 없음 그룹의 w7_bp·rho7_bp_d·m7·five_hour_state" \
  "$(printf '%s' "$line" | jq -c '.groups[] | select(.group == "acct:b") | [.w7_bp, .rho7_bp_d, .m7, .five_hour_state]')" '[0,null,null,"unlimited"]'
c=$(ctx "$OBN")
check "관측: 같은 문맥의 분류 그룹 acct:b 에 rt_w7 을 직접 돌려도 0" \
  "$(printf '%s' "$c" | bash "$TR_ROUTE" classify \
     | ( . "$TR_ROUTE"; jq -r --argjson c "$c" "$(route__jq_lib)"' .groups[] | select(.group == "acct:b") | [.windows.five_hour.state, rt_w7($c; .; rt_admit_core($c; .; null).cost)] | map(tostring) | join(" ")' ))" "unlimited 0"

P="$OB/wait"
rc=0; out=$(obtxn "$P" "$OBWAIT") || rc=$?
check "관측: WAIT 거래가 관측 줄 하나를 쓴다" "$rc/$(printf '%s' "$out" | jq -r .verdict)/$(obn "$P")" "0/WAIT/1"
line=$(cat "$P/observe/route.jsonl" 2>/dev/null)
check "관측: WAIT 줄은 계정·근거 null, op none" "$(printf '%s' "$line" | jq -c '[.verdict, .account, .basis, .op]')" '["WAIT",null,null,"none"]'
check "관측: WAIT 줄의 group 은 봉투의 group" "$(printf '%s' "$line" | jq -c .group)" "$(printf '%s' "$out" | jq -c .group)"
check "관측: 쓰지 않는 결정은 표 디렉터리를 만들지 않는다" "$([ -e "$P/leases" ] && printf 있음 || printf 없음)" "없음"

P="$OB/park"
out=$(obtxn "$P" '.inventory = {state: "corrupt"}')
check "관측: PARK 봉투는 줄을 더하지 않는다" "$(printf '%s' "$out" | jq -r .verdict)/$(obn "$P")" "PARK/0"
mkdir -p "$P/leases"
printf '{' > "$P/leases/r9+x.lease"
out=$(obtxn "$P" '.')
check "관측: 깨진 표의 PARK 도 줄을 더하지 않는다" "$(printf '%s' "$out" | jq -r .reason)/$(obn "$P")" "lease-table-corrupt/0"

# 관측 디렉터리 자리에 일반 파일이 있으면 쓸 수 없다. 봉투·rc 는 쓸 수 있는 실행과 같다.
for v in WAIT GRANT; do
  if [ "$v" = WAIT ]; then f="$OBWAIT"; else f="$OBF"; fi
  rc1=0; o1=$(obtxn "$OB/ok-$v" "$f" 2>"$OB/ok-$v.err") || rc1=$?
  mkdir -p "$OB/ro-$v"
  printf 'x\n' > "$OB/ro-$v/observe"
  rc2=0; o2=$(obtxn "$OB/ro-$v" "$f" 2>"$OB/ro-$v.err") || rc2=$?
  if [ "$v" = GRANT ]; then
    o1=$(printf '%s' "$o1" | jq -c 'del(.nonce)'); o2=$(printf '%s' "$o2" | jq -c 'del(.nonce)')
  fi
  check "관측: 쓸 수 없는 관측 디렉터리에서 $v 봉투·rc 가 같다" "$rc2/$o2" "$rc1/$o1"
  check "관측: 쓸 수 없는 관측 디렉터리에서 $v 경고 한 줄" \
    "$(wc -l < "$OB/ro-$v.err" | tr -d ' ')/$(grep -c '관측 로그' "$OB/ro-$v.err")/$(wc -c < "$OB/ok-$v.err" | tr -d ' ')" "1/1/0"
done

# 정리. 보존 나이를 작게 정해 오래된 줄·다른 스키마 줄·깨진 줄이 지워지고, 최근 줄과
# 새 줄이 남는다. 문턱은 그 둘의 바이트 합과 같게 둔다.
P="$OB/prune"
newl=$(cat "$OB/wait/observe/route.jsonl")
recent=$(printf '%s' "$FXO1" | jq -c --argjson t "$((NOW - 60))" '.at = $t')
old=$(printf '%s' "$FXO1" | jq -c --argjson t "$((NOW - 2000))" '.at = $t')
lim=$(( $(printf '%s\n%s\n' "$recent" "$newl" | wc -c | tr -d ' ') ))
mkdir -p "$P/observe"
{
  printf '%s\n' "$old"
  printf '%s\n' "$FXO1" | jq -c '.schema = "cc-cmds-route-observe v0" | .at = '"$NOW"
  printf '{\n'
  printf '%s\n' "$recent"
} > "$P/observe/route.jsonl"
OBW="$WRAPO" obtxn "$P" "$OBWAIT" TRO_MAX="$lim" TRO_KEEP=1000 >/dev/null
check "관측 정리: 오래된·다른 스키마·깨진 줄이 지워지고 최근 줄과 새 줄이 남는다" \
  "$(cat "$P/observe/route.jsonl")" "$recent
$newl"
P="$OB/prune-keep"
mkdir -p "$P/observe"
printf '%s\n' "$old" > "$P/observe/route.jsonl"
OBW="$WRAPO" obtxn "$P" "$OBWAIT" TRO_MAX=16777216 TRO_KEEP=1000 >/dev/null
check "관측 정리: 문턱 아래면 오래된 줄도 지우지 않는다" "$(obn "$P")/$(sed -n 1p "$P/observe/route.jsonl")" "2/$old"
P="$OB/prune-tail"
mkdir -p "$P/observe"
r2=$(printf '%s' "$recent" | jq -c '.lineage = "I9"')
printf '%s\n%s\n' "$recent" "$r2" > "$P/observe/route.jsonl"
OBW="$WRAPO" obtxn "$P" "$OBWAIT" TRO_MAX="$lim" TRO_KEEP=1000 >/dev/null
check "관측 정리: 그래도 넘치면 최신 줄부터 문턱 안만 남는다" "$(cat "$P/observe/route.jsonl")" "$r2
$newl"

# 관측 로그 락이 살아 있는 보유자에게 잡혀 있으면 봉투는 그대로이고 줄은 버려진다.
P="$OB/locked"
mkdir -p "$P/observe/.lock"
printf '%s\n%s\n' "$TR_HOLDER" "$TR_HOLDER_FP" > "$P/observe/.lock/owner"
rc=0; out=$(OBW="$WRAPO" obtxn "$P" "$OBWAIT" TRO_MAX=16777216 TRO_KEEP=10368000 TRO_LOCK=0 2>"$OB/locked.err") || rc=$?
check "관측: 락이 잡혀 있으면 봉투·rc 가 같다" "$rc/$out" "0/$(obtxn "$OB/wait2" "$OBWAIT")"
check "관측: 락이 잡혀 있으면 줄을 버리고 경고한다" \
  "$(obn "$P")/$(grep -c '관측 로그 락을 잡지 못해' "$OB/locked.err")/$([ -d "$P/observe/.lock" ] && printf 남음)" "0/1/남음"

# ===========================================================================
# 운용 단계와 쉼 정렬. cc-lane 이 쓰는 `phase.json` 을 읽어 단계를 정하고, 쉼이면
# 주간 여유 r7 이 문턱 T 아래인 계정부터 쓴다. 공유 문맥 `base` 는 유효한 몰아 쓰기를
# 선언하므로, 단계를 지운 문맥이 쉼이다. 비용은 위 주입값이라 기본 비율 ρ 는
# 0.08/0.3 이고, 몰아 쓰기 8시간의 T 는 round(ρ × 8000 × 28800 / 18000) = 3413 이다.
# ===========================================================================
tr_sha256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{print $1}'; }
PH_FX="$repo_root/tests/fixtures/route-phase-contract"
PH_BURST_SHA=ef7b156975cf5ec88a846b98f05b61b1fa6b506a1e4a6eb1d080ad03a04333d5
PH_CASES_SHA=da977d094925ddaa6bc444ebfc9a7c6963ebfa4e7853506922b797a6737338af
PH="$WORK/ph"
mkdir -p "$PH"
check "단계 계약: 쓰는 쪽 바이트의 SHA-256 이 cc-lane 리터럴과 같다" "$(tr_sha256 "$PH_FX/phase-burst.json")" "$PH_BURST_SHA"
check "단계 계약: 판독 사례 파일의 SHA-256 이 cc-lane 리터럴과 같다" "$(tr_sha256 "$PH_FX/phase-reader-cases.jsonl")" "$PH_CASES_SHA"
check "단계 계약: 판독 사례는 21줄이다" "$(wc -l < "$PH_FX/phase-reader-cases.jsonl" | tr -d ' ')" 21
check "단계 계약: 쓰는 쪽 바이트가 유효한 몰아 쓰기로 읽힌다" \
  "$(bash "$TR_ROUTE" phase-read "$PH_FX/phase-burst.json" | jq -c .phase)" \
  '{"state":"valid","phase":"burst","until_epoch":1792197402,"burst_length_s":28800}'
# 사례마다 바이트를 파일로 쓰고(입력이 null 이면 쓰지 않는다) 판독기와 `rt_phase` 를
# 거친 결과를 기대값과 견준다.
while IFS= read -r ph_line; do
  ph_name=$(printf '%s' "$ph_line" | jq -r .name)
  mkdir -p "$PH/case/$ph_name"
  ph_f="$PH/case/$ph_name/phase.json"
  if [ "$(printf '%s' "$ph_line" | jq -r '.input != null')" = true ]; then
    printf '%s' "$ph_line" | jq -j .input > "$ph_f"
  fi
  ph_norm=$(bash "$TR_ROUTE" phase-read "$ph_f" | jq -c .phase)
  ph_got=$( . "$TR_ROUTE"; jq -cn --argjson n "$ph_norm" --argjson now "$(printf '%s' "$ph_line" | jq .now)" \
    "$(route__jq_lib)"' rt_phase({now: $now, phase: $n}) | {phase, source: .phase_source, burst_length_s, burst_length_source}' )
  check "단계 계약: 판독 사례 $ph_name" "$ph_got" \
    "$(printf '%s' "$ph_line" | jq -c '{phase, source, burst_length_s, burst_length_source}')"
done < "$PH_FX/phase-reader-cases.jsonl"

# phase-read 의 경로와 실패 모양. 판독기는 언제나 rc 0 이다.
phr() { bash "$TR_ROUTE" phase-read "$@"; }
PH_ABS='{"state":"absent","phase":null,"until_epoch":null,"burst_length_s":null}'
PH_COR='{"state":"corrupt","phase":null,"until_epoch":null,"burst_length_s":null}'
mkdir -p "$PH/xdg/cc-lane" "$PH/dir.json"
cp "$PH_FX/phase-burst.json" "$PH/xdg/cc-lane/phase.json"
ln -s "$PH/xdg/cc-lane/phase.json" "$PH/link.json"
: > "$PH/empty.json"
printf '%s\n%s\n' '{"schema":"cc-lane-phase v1","phase":"rest","set_at_epoch":1,"until_epoch":null,"burst_length_s":60}' \
  '{"schema":"cc-lane-phase v1","phase":"rest","set_at_epoch":1,"until_epoch":null,"burst_length_s":60}' > "$PH/two.json"
check "phase-read 기본 경로는 XDG_STATE_HOME 아래" "$(env XDG_STATE_HOME="$PH/xdg" bash "$TR_ROUTE" phase-read | jq -c '[.path, .phase.state]')" \
  "[\"$PH/xdg/cc-lane/phase.json\",\"valid\"]"
check "phase-read 기본 경로는 XDG_STATE_HOME 이 비면 HOME 의 .local/state 아래" \
  "$(env XDG_STATE_HOME= HOME="$PH/h" bash "$TR_ROUTE" phase-read)" "{\"path\":\"$PH/h/.local/state/cc-lane/phase.json\",\"phase\":$PH_ABS}"
check "phase-read 기본 경로를 유도할 수 없으면 경로 null 과 absent" "$(env XDG_STATE_HOME= HOME= bash "$TR_ROUTE" phase-read)" \
  "{\"path\":null,\"phase\":$PH_ABS}"
check "phase-read 상대 경로 기준은 경로 null 과 absent" "$(env XDG_STATE_HOME=rel bash "$TR_ROUTE" phase-read | jq -c .path)" null
check "phase-read 상대 경로 인자는 손상" "$(phr rel/phase.json | jq -c .phase)" "$PH_COR"
check "phase-read 심링크는 손상" "$(phr "$PH/link.json" | jq -c .phase)" "$PH_COR"
check "phase-read 디렉터리는 손상" "$(phr "$PH/dir.json" | jq -c .phase)" "$PH_COR"
check "phase-read 빈 파일은 손상" "$(phr "$PH/empty.json" | jq -c .phase)" "$PH_COR"
check "phase-read 값이 둘인 파일은 손상" "$(phr "$PH/two.json" | jq -c .phase)" "$PH_COR"
check "phase-read 없는 하위 경로는 absent" "$(phr "$PH/no/such/phase.json" | jq -c .phase)" "$PH_ABS"
if [ "$(id -u)" != "0" ]; then
  mkdir -p "$PH/locked/cc-lane"
  chmod 000 "$PH/locked"
  check "phase-read 검색할 수 없는 상위 아래는 손상" "$(phr "$PH/locked/cc-lane/phase.json" | jq -c .phase)" "$PH_COR"
  chmod 700 "$PH/locked"
fi
rc=0; out=$(phr a b 2>"$PH/usage.err") || rc=$?
check "phase-read 인자 초과 → rc 2, 사용법은 표준 오류" "$rc|$out|$(grep -c '^usage: route.sh phase-read' "$PH/usage.err")" "2||1"
check "phase-read 는 판독만 한다(파일·디렉터리를 만들지 않는다)" \
  "$( [ -e "$PH/no" ] && printf 있음 || printf 없음)/$( [ -e "$PH/h" ] && printf 있음 || printf 없음)" "없음/없음"

# 봉투의 `order`. 몰아 쓰기는 단계 칸과 고른 근거 칸을 채우고 문턱 칸은 null 이다.
# 문맥에 유지 설정이 없으니 직전 계정과 유지 문턱은 null 이고, a(1000) 와 b(2000) 를
# 가른 것은 분산이다.
expect "몰아 쓰기 GRANT 의 order 는 단계 칸과 근거 칸만 채운다" "$(decide '.')" \
  ".verdict == \"GRANT\" and .order == {phase: \"burst\", phase_source: \"declared\", until_epoch: ($NOW + 3600),
    burst_length_s: 28800, burst_length_source: \"declared\", threshold_bp: null, ratio_source: null, tier: null,
    r7_bp: null, admitted: null, picked_by: \"spread\", load5_bp: 1000, affinity_account: null, affinity_hold_bp: null,
    ask_need_bp: null, ask_r7_bp: null, ask_fits: null, ask_avoided: null,
    pressure_bp_h: 0, five_hour_state: \"known\", five_hour_basis: null, five_hour_mismatch: null,
    reset_loss_bp: null, reset_loss_cands: {}, reset_loss_rate: {}}"
expect "단계 기록이 없으면 쉼/absent 이고 문턱을 싣는다" "$(decide 'del(.phase)')" \
  '.order | .phase == "rest" and .phase_source == "absent" and .until_epoch == null and .burst_length_s == 28800
   and .burst_length_source == "default" and .threshold_bp == 3413 and .ratio_source == "default"'
expect "손상 기록은 쉼/corrupt" "$(decide '.phase = {state: "corrupt", phase: null, until_epoch: null, burst_length_s: null}')" \
  '.order.phase == "rest" and .order.phase_source == "corrupt" and .order.threshold_bp == 3413'
expect "기한에 닿은 몰아 쓰기는 쉼/expired" "$(decide '.phase.until_epoch = $now')" \
  ".order.phase == \"rest\" and .order.phase_source == \"expired\" and .order.until_epoch == $NOW"
expect "기한이 읽는 쪽 상한을 넘는 몰아 쓰기는 쉼/corrupt" "$(decide '.phase.until_epoch = ($now + 86701)')" \
  '.order.phase == "rest" and .order.phase_source == "corrupt"'
expect "기한이 읽는 쪽 상한과 같으면 몰아 쓰기다" "$(decide '.phase.until_epoch = ($now + 86700)')" \
  '.order.phase == "burst" and .order.phase_source == "declared"'
expect "쉼 선언은 쉼/declared" "$(decide '.phase.phase = "rest" | .phase.until_epoch = null')" \
  '.order.phase == "rest" and .order.phase_source == "declared"'
expect "몰아 쓰기 시간이 범위 밖이면 28800 과 default 로 문턱을 센다" \
  "$(decide '.phase.phase = "rest" | .phase.burst_length_s = 59')" \
  '.order.burst_length_s == 28800 and .order.burst_length_source == "default" and .order.threshold_bp == 3413'
expect "쉼의 문턱은 선언한 몰아 쓰기 시간으로 센다" "$(decide '.phase.phase = "rest" | .phase.burst_length_s = 14400')" \
  '.order.burst_length_s == 14400 and .order.burst_length_source == "declared" and .order.threshold_bp == 1707'
expect "붙든 임대의 재부여는 order 를 싣지 않는다" \
  "$(decide 'del(.phase) | ITEMS([LG("r1"; "S1"; "a"; true)]) | REQ({nonce: "n-r1-S1"})')" \
  '.verdict == "GRANT" and .account == "a" and (has("order") | not)'
expect "죽은 임대의 재개 부여는 쉼에서도 단계 칸만 채운다" \
  "$(decide 'del(.phase) | REQ({event: "resume", bound_account: "a"})')" \
  '.verdict == "GRANT" and .basis == "resume-bound" and .order.phase == "rest" and .order.phase_source == "absent"
   and .order.threshold_bp == null and .order.tier == null and .order.admitted == null'

# 쉼 정렬. 주간 리셋이 하루 뒤라 W7 은 모두 0 이고, 5시간 사용은 같다. r7 은
# b 2500·a 3000(문턱 아래), d 9000·c 8000(문턱 위)이다.
RS='ONLY(["a","b","c","d"]) | USE([UA("a"; 0.1; 0.7), UA("b"; 0.1; 0.75), UA("c"; 0.1; 0.2), UA("d"; 0.1; 0.1)])'
RS_REST="del(.phase) | $RS"
# rs_order <필터> — 고른 계정을 인벤토리에서 빼 가며 GRANT 가 끊길 때까지의 순서.
rs_order() {
  local ex='[]' a out="" i=0
  while [ "$i" -lt 8 ]; do
    a=$(decide "$1 | .inventory.accounts |= map(select(.id as \$x | $ex | any(.[]; . == \$x) | not))" \
          | jq -r 'if .verdict == "GRANT" then (.account // "") else "" end')
    [ -n "$a" ] || break
    out="${out:+$out }$a"
    ex=$(jq -cn --argjson e "$ex" --arg a "$a" '$e + [$a]')
    i=$((i + 1))
  done
  printf '%s' "$out"
}
check "몰아 쓰기 순서는 남은 양이 큰 순이다" "$(rs_order "$RS")" "d c a b"
check "쉼 순서는 문턱 아래 작은 순, 그다음 문턱 위 큰 순이다" "$(rs_order "$RS_REST")" "b a d c"
expect "쉼 GRANT 는 문턱·출처·층·r7·층별 후보 수를 싣는다" "$(decide "$RS_REST")" \
  '.account == "b" and .order.threshold_bp == 3413 and .order.ratio_source == "default" and .order.tier == "below"
   and .order.r7_bp == 2500 and .order.admitted == {below: 2, above: 2, unknown: 0}'
expect "문턱 아래가 없으면 문턱 위에서 r7 큰 쪽을 쓴다" "$(decide "$RS_REST | ONLY([\"c\",\"d\"])")" \
  '.account == "d" and .order.tier == "above" and .order.r7_bp == 9000 and .order.admitted == {below: 0, above: 2, unknown: 0}'
# 중괄호가 든 필터는 작은따옴표 변수로 둔다 — 명령 치환 안에서는 중괄호 확장이 일어난다.
RS_SIG='ITEMS([LR("r2"; "S9"; "c"; "grant"; {five_hour: 0, seven_day: 5200}; true; 1)])'
expect "다른 런의 주간 예약 σ7 도 r7 에서 뺀다" "$(decide "$RS_REST | $RS_SIG")" \
  '.account == "b" and .order.admitted == {below: 3, above: 1, unknown: 0}'
check "σ7 을 뺀 c(2800) 는 문턱 아래 b 와 a 사이에 든다" "$(rs_order "$RS_REST | $RS_SIG")" "b c a d"
expect "r7 이 문턱과 같으면 문턱 위다" \
  "$(decide "del(.phase) | ONLY([\"e\"]) | USE([UB(\"e\"; 1000; 6587)])")" \
  '.order.r7_bp == 3413 and .order.threshold_bp == 3413 and .order.tier == "above"'
expect "r7 이 문턱보다 1 작으면 문턱 아래다" \
  "$(decide "del(.phase) | ONLY([\"e\"]) | USE([UB(\"e\"; 1000; 6588)])")" \
  '.order.r7_bp == 3412 and .order.tier == "below"'
expect "주간 리셋이 지난 계정의 r7 은 10000 − σ7 이다" \
  "$(decide "del(.phase) | ONLY([\"r\"]) | USE([UW(\"r\"; W(0.1; \$now + 3600); W(0.9; \$now - 10))])")" \
  '.account == "r" and .order.r7_bp == 10000 and .order.tier == "above"'
expect "주간 창을 모르는 계정은 층 unknown 이고 r7 을 세지 않는다" \
  "$(decide "del(.phase) | ONLY([\"u\"]) | USE([UW(\"u\"; W(0.1; \$now + 3600); null)])")" \
  '.verdict == "GRANT" and .account == "u" and .order.tier == "unknown" and .order.r7_bp == null
   and .order.admitted == {below: 0, above: 0, unknown: 1}'
expect "주간 창을 모르는 계정은 쉼에서도 K 계정 뒤다" \
  "$(decide "del(.phase) | ONLY([\"u\",\"c\"]) | USE([UW(\"u\"; W(0.1; \$now + 3600); null), UA(\"c\"; 0.1; 0.2)])")" \
  '.account == "c" and .order.admitted == {below: 0, above: 1, unknown: 1}'
expect "같은 r7 이면 이 런이 붙든 계정이 먼저다" \
  "$(decide "$RS_REST | ONLY([\"c\",\"c2\"]) | USE([UA(\"c\"; 0.1; 0.2), UA(\"c2\"; 0.1; 0.2)]) | .sticky = [\"c2\"]")" '.account == "c2"'
expect "같은 r7 에 붙든 계정이 없으면 id 순이다" \
  "$(decide "$RS_REST | ONLY([\"c\",\"c2\"]) | USE([UA(\"c\"; 0.1; 0.2), UA(\"c2\"; 0.1; 0.2)])")" '.account == "c"'

# 문턱 비율. 두 창이 모두 위생을 통과한 표본의 Σd7/Σd5 이고, Σd5 가 최소 질량
# 2.0 에 못 미치면 기본 비율이다. 세 표본 d5 0.9·d7 0.09 면 ρ 0.1, T 1280 이다.
# 표본은 review 부류라 implement 요청의 입장 비용 칸에는 닿지 않고, 비율은 부류를
# 가리지 않고 기기 전체를 더한다.
RHO_JQ='
def RCFG: {max_age_s: 604800, max_n: 40, min_n: 3, floor: {five_hour: 0.01, seven_day: 0.005}, hygiene: {min_frames: 3, min_cover: 0.5}};
def RWIN($u0; $d; $te): {u0: $u0, u1: ($u0 + $d), r0: ($now + 3600), r1: ($now + 3600), n: 5, t0: ($te - 100), t1: $te};
def RSMP($i; $d5; $d7):
  ($now - 1000 * ($i + 1)) as $te
  | {schema: "cc-cmds-cost-sample v1", run_id: "rr", lineage: ("l" + ($i | tostring)), log: ("r-\($i).json"),
     kind: "review", account: "a", t_start: ($te - 100), t_end: $te, duration_ms: 100000, usd: 1, cli: "x",
     windows: ({} + (if $d5 == null then {} else {five_hour: RWIN(0.05; $d5; $te)} end)
                  + (if $d7 == null then {} else {seven_day: RWIN(0.5; $d7; $te)} end))};
def RHO($xs): .config.cost = RCFG | .config.rest_min_mass = 2.0 | .cost_samples = ([$xs[] | tojson] | join("\n"));
'
rho_order() { decide "$RHO_JQ $RS_REST | $1" | jq -c '[.order.ratio_source, .order.threshold_bp]'; }
check "Σd5 가 최소 질량 이상이면 측정 비율로 문턱을 센다" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.9; 0.09)])')" '["measured",1280]'
check "Σd5 가 최소 질량에 못 미치면 기본 비율" "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.6; 0.09)])')" '["default",3413]'
check "최소 질량이 문맥에 없으면 기본 비율" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.9; 0.09)]) | del(.config.rest_min_mass)')" '["default",3413]'
check "최소 질량이 수가 아니면 기본 비율" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.9; 0.09)]) | .config.rest_min_mass = "2"')" '["default",3413]'
check "한 창만 있는 표본은 비율에 들지 않는다" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.9; null)] + [range(3; 6) | RSMP(.; null; 0.09)])')" '["default",3413]'
check "한 창이라도 위생을 통과하지 못한 표본은 비율에 들지 않는다" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.9; 0.09) | .windows.seven_day.n = 2])')" '["default",3413]'
check "비용 설정이 결함이면 오류 없이 기본 비율" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.9; 0.09)]) | .config.cost.max_n = "40"')" '["default",3413]'
check "표본 원문이 문자열이 아니면 오류 없이 기본 비율" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0.9; 0.09)]) | .cost_samples = null')" '["default",3413]'
check "5시간 증가가 모두 0 이면 오류 없이 기본 비율" \
  "$(rho_order 'RHO([range(0; 3) | RSMP(.; 0; 0.09)]) | .config.rest_min_mass = 0')" '["default",3413]'
check "측정 비율은 몰아 쓰기 순서를 바꾸지 않는다" \
  "$(rs_order "$RHO_JQ $RS | RHO([range(0; 3) | RSMP(.; 0.9; 0.09)])")" "d c a b"

# 수집. 상태 루트의 기록이 문맥 `.phase` 로 실린다.
tr_phase_gather_case() {
  local cfg rc req='{"run_id":"r1","lineage":"S1","event":"first","kind":"implement"}'
  export RUN_DIR="$WORK/pg/run" RUN_PACE_ROOT="$WORK/pg/pace"
  mkdir -p "$RUN_DIR" "$XDG_STATE_HOME/cc-lane"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  cp "$PH_FX/phase-burst.json" "$XDG_STATE_HOME/cc-lane/phase.json"
  cfg=$(route_gather_context "$req" /seat)
  check "gather 는 단계 기록의 정규형을 phase 에 싣는다" "$(printf '%s' "$cfg" | jq -c '.phase')" \
    '{"state":"valid","phase":"burst","until_epoch":1792197402,"burst_length_s":28800}'
  check "gather 의 config 는 최소 질량을 싣는다" "$(printf '%s' "$cfg" | jq -r '.config.rest_min_mass | type')" "number"
  printf '{' > "$XDG_STATE_HOME/cc-lane/phase.json"
  rc=0; cfg=$(route_gather_context "$req" /seat 2>"$WORK/pg/err") || rc=$?
  check "깨진 단계 기록에도 gather 는 rc 0 이고 corrupt 를 싣는다" \
    "$rc/$(printf '%s' "$cfg" | jq -r '.phase.state')/$(wc -c < "$WORK/pg/err" | tr -d ' ')" "0/corrupt/0"
  rm -f "$XDG_STATE_HOME/cc-lane/phase.json"
  rc=0; cfg=$(XDG_STATE_HOME=rel route_gather_context "$req" /seat 2>/dev/null) || rc=$?
  check "단계 경로를 유도할 수 없어도 gather 는 단계 때문에 닫지 않는다" \
    "$(printf '%s' "$cfg" | jq -r '.phase.state // "닫힘"')" "absent"
}
tr_in_run "$TR_RUN_SH" tr_phase_gather_case

# ===========================================================================
# 리셋권. cc-lane 이 발행하는 계약 고정 입력을 `usage-read` 로 읽어 그대로 문맥에
# 넣는다. 인벤토리는 고정 입력의 계정으로 통째로 바꾸고 `config_dir` 를 고정 입력
# 값과 맞춘다 — `A($id)` 의 디렉터리를 그대로 두면 `mismatch` 가 켜진다. 비용은 위
# 주입값이라 ρ7 = (800/3000)·8000/18000 bp/초다.
# ===========================================================================
FX="$repo_root/tests/fixtures/route-usage-contract/usage-reset-passes.json"
FX_NOW=1800000000
FX_SHA=49e00ea5cfa94659e50fd92dd560571fa6ed582712174de4af99e66f7a54d14d
FX_JQ='
def FXINV: .inventory.accounts = [.usage.accounts[].id | A(.) + {config_dir: ("/fixture/" + .)}];
def FONLY($ids): .inventory.accounts = [$ids[] | A(.) + {config_dir: ("/fixture/" + .)}];
def UAC($id; f): .usage.accounts |= map(if .id == $id then f else . end);
def UCOPY($from; $id): .usage.accounts += [.usage.accounts[] | select(.id == $from) | .id = $id | .config_dir = ("/fixture/" + $id)];
def DL($s): .deadline = {deadline_epoch: ($now + $s), expected_duration_s: 600};
def R4: FONLY(["full"]) | REQ({event: "resume", bound_account: "full"}) | DL(86400);
'
# fxctx <now> <usage 정규형> <필터> — 고정 입력 문맥. 필터는 인벤토리를 맞춘 뒤에 돈다.
fxctx() {
  jq -cn --argjson now "$1" --argjson fxu "$2" --arg schema "$LEASE_SCHEMA" \
    --argjson k5 "$TK5" --argjson k7 "$TK7" --argjson ks "$TKS" --argjson c5 "$TC5" --argjson c7 "$TC7" \
    --argjson cap "$TCAP" --argjson r5 "$TR5" --argjson r7 "$TR7" --arg bp "$TR_NO_BORROW" \
    "$TR_JQ $FX_JQ base | .usage = \$fxu | FXINV | $3"
}
fxdecide() { fxctx "$FX_NOW" "$FXU" "$1" | bash "$TR_ROUTE" decide; }
# fx_w7 <필터> <그룹> — 분류기가 만든 그룹 보기에 rt_w7 을 직접 돌린다.
fx_w7() {
  local c
  c=$(fxctx "$FX_NOW" "$FXU" "$1")
  printf '%s' "$c" | bash "$TR_ROUTE" classify \
    | ( . "$TR_ROUTE"; jq -r --argjson c "$c" --argjson cost "$TCOST" --arg g "$2" \
          "$(route__jq_lib)"' .groups[] | select(.group == $g) | rt_w7($c; .; $cost)' )
}
# fx_order <필터> — 고른 계정을 인벤토리에서 빼 가며 GRANT 가 끊길 때까지의 순서.
fx_order() {
  local ex='[]' a out="" i=0
  while [ "$i" -lt 8 ]; do
    a=$(fxdecide "$1 | .inventory.accounts |= map(select(.id as \$x | $ex | any(.[]; . == \$x) | not))" \
          | jq -r 'if .verdict == "GRANT" then (.account // "") else "" end')
    [ -n "$a" ] || break
    out="${out:+$out }$a"
    ex=$(jq -cn --argjson e "$ex" --arg a "$a" '$e + [$a]')
    i=$((i + 1))
  done
  printf '%s' "$out"
}

check "라우터-9: 고정 입력 바이트의 SHA-256 이 cc-lane 리터럴과 같다" "$(tr_sha256 "$FX")" "$FX_SHA"
FXU=$(bash "$TR_ROUTE" usage-read "$FX" "$FX_NOW")
expect "고정 입력이 지금 1800000000 에서 신선하게 읽힌다" "$FXU" '.state == "valid" and .fresh == true and (.accounts | length) == 5'
check "고정 입력: 다섯 계정 모두 5시간 한도 발행 상태를 싣는다" \
  "$(printf '%s' "$FXU" | jq -c '[.accounts[] | "\(.id)=\(.five_hour_limit.state)/\(.five_hour_limit.source)"]')" \
  '["work=limited/auto","busy=limited/auto","late=limited/auto","full=limited/auto","spare=unknown/auto"]'
check "고정 입력: work 그룹은 발행 판정 limited 라 known/published, spare 는 발행 판정이 없다" \
  "$(fxctx "$FX_NOW" "$FXU" '.' | bash "$TR_ROUTE" classify \
     | jq -c --arg w "org:1111111111111111" '[.groups[] | select(.group == $w or .group == "acct:spare")
         | "\(.group)=\(.windows.five_hour.state)/\(.windows.five_hour.basis // "-")/\(.windows.five_hour.mismatch // "-")"] | sort')" \
  '["acct:spare=unknown/-/-","org:1111111111111111=known/published/-"]'

G_WORK='org:1111111111111111'; G_BUSY='org:2222222222222222'; G_LATE='org:3333333333333333'
G_FULL='org:4444444444444444'; G_FULL2='org:5555555555555555'

# 라우터-1 — 버려질 한도가 5시간 여유보다 앞선다. W7 이 둘 다 0 인 work(1250)·late(1000)
# 는 5시간 부하가 작은 late 가 먼저다. busy 는 r7 7000, 주간 리셋까지 7200초, 5시간 창
# 4000 에 창 리셋까지 3600초, 5시간 리셋권 하나라 X5 = 6000 + 10000 + 10000 = 26000 이고,
# k_ppm 266667 의 M7 ≈ 6933.34 를 빼 W7 은 67 이다.
check "라우터-1: busy 의 W7" "$(fx_w7 '.' "$G_BUSY")" 67
check "라우터-1: work 의 W7" "$(fx_w7 '.' "$G_WORK")" 0
check "라우터-1: late 의 W7" "$(fx_w7 '.' "$G_LATE")" 0
expect "라우터-1: busy 를 고른다" "$(fxdecide '.')" '.verdict == "GRANT" and .basis == "first" and .account == "busy" and .config_dir == "/fixture/busy"'
check "라우터-1: 순서" "$(fx_order '.')" "busy late work spare"

# 라우터-2 — 리셋 전에 만료되는 주간 리셋권이 순서를 바꾼다. late 변형은 리셋권을 만료
# 직전(지금 + 140000초)에 누르면 주간 리셋까지 15000초가 남고, 5시간 창을 모르는 식의
# X5 = 20000 에 k_ppm 266667 의 M7° ≈ 5333.34 라 리셋권 항이 4667 이다. 리셋권 없는 기본
# 항은 0 이므로 late 가 busy(67) 보다 앞선다.
LATE2='UAC("late"; .windows.five_hour.utilization = 0.4 | .windows.seven_day.utilization = 0.1
  | .windows.seven_day.resets_at_epoch = 1800155000 | .reset_passes.held[0].expires_at_epoch = 1800140000)'
check "라우터-2: late 변형의 W7" "$(fx_w7 "$LATE2" "$G_LATE")" 4667
check "라우터-2: 순서" "$(fx_order "$LATE2")" "late busy work spare"
expect "라우터-2: work·late 중 late" "$(fxdecide "$LATE2 | FONLY([\"work\",\"late\"])")" '.verdict == "GRANT" and .account == "late"'
expect "라우터-2: late 리셋권을 지우면 work" "$(fxdecide "$LATE2 | UAC(\"late\"; del(.reset_passes)) | FONLY([\"work\",\"late\"])")" '.verdict == "GRANT" and .account == "work"'
expect "라우터-2: late 리셋권이 unknown 이면 work" "$(fxdecide "$LATE2 | UAC(\"late\"; .reset_passes.held[0].kind = \"unknown\") | FONLY([\"work\",\"late\"])")" '.verdict == "GRANT" and .account == "work"'
check "라우터-2: 리셋권을 지운 전체 순서" "$(fx_order "$LATE2 | UAC(\"late\"; del(.reset_passes))")" "busy work late spare"

# 라우터-4 — 오늘이면 마감 PARK 일 자리에서 누를 수 있는 리셋권이 마감 없는 대기를 낸다.
R4_RESERVE='{"group":"org:4444444444444444","account":"full","pass_id":"rp-0000000e","kind":"seven_day","expires_at_epoch":1800864000}'
r4=$(fxdecide 'R4')
r4today=$(fxdecide 'R4 | del(.deadline)')
expect "라우터-4: 마감이 없으면 오늘의 리셋 시각 대기" "$r4today" '.verdict == "WAIT" and .reason == "resume-bound-no-room" and .until_epoch == 1800432000'
expect "라우터-4: 예비 공급 WAIT" "$r4" ".verdict == \"WAIT\" and .until_epoch == null and .reason == \"resume-bound-no-room\" and .account == \"full\" and .group == \"$G_FULL\" and .cost == $TCOST and .reserve == $R4_RESERVE"
check "라우터-4: 비용은 같은 요청의 오늘 값" "$(printf '%s' "$r4" | jq -c .cost)" "$(printf '%s' "$r4today" | jq -c .cost)"
r4core() { printf '%s' "$1" | jq -c '{verdict, reason, account, group, until_epoch, cost, reserve}'; }

# 라우터-4b — 창 소진에서도 리셋권이 덮는 창이면 예비 공급이다.
EXH='UAC("full"; .windows.seven_day.utilization = 1.0 | .exhausted_until_epoch = 1800432000)'
expect "라우터-4b: 소진 계정의 예비 공급 WAIT" "$(fxdecide "$EXH | R4")" ".verdict == \"WAIT\" and .until_epoch == null and .reason == \"resume-bound-exhausted\" and .account == \"full\" and .cost == $TCOST and .reserve == $R4_RESERVE"
expect "라우터-4b: 마감이 없으면 오늘의 소진 대기" "$(fxdecide "$EXH | R4 | del(.deadline)")" '.verdict == "WAIT" and .reason == "resume-bound-exhausted" and .until_epoch == 1800432000 and (has("reserve") | not)'

# 라우터-3 — 같은 그룹 두 계정의 리셋권은 id 로 한 번이다.
TWO='UCOPY("full"; "full-b") | FONLY(["full","full-b"])'
got=$(fxctx "$FX_NOW" "$FXU" "$TWO" | bash "$TR_ROUTE" classify | jq -c --arg g "$G_FULL" '[.groups[] | select(.group == $g) | .passes[].id]')
check "라우터-3: 두 계정 그룹의 passes 에 rp-0000000e 하나" "$got" '["rp-0000000e"]'
check "라우터-3: 두 계정 그룹에서도 라우터-4 판정" "$(r4core "$(fxdecide "UCOPY(\"full\"; \"full-b\") | R4 | FONLY([\"full\",\"full-b\"])")")" "$(r4core "$r4")"

# 라우터-5 — 누를 수 있는 리셋권이 없으면 오늘의 마감 PARK.
for v in 'UAC("full"; .reset_passes.held[0].kind = "unknown")' 'UAC("full"; .reset_passes.held[0].kind = "bogus")' \
         'UAC("full"; .reset_passes.held[0].expires_at_epoch = 1799999999)' 'UAC("full"; del(.reset_passes))' \
         "$EXH | UAC(\"full\"; .reset_passes.held[0].kind = \"five_hour\")"; do
  expect "라우터-5: $v → 마감 PARK" "$(fxdecide "$v | R4")" '.verdict == "PARK" and .reason == "deadline" and (has("reserve") | not)'
done
r4del=$(fxdecide 'UAC("full"; del(.reset_passes)) | R4')

# 라우터-10 — 형이 틀린 리셋권 기록은 지운 것과 같다.
for v in 'UAC("full"; .reset_passes = null)' 'UAC("full"; .reset_passes.held = null)' 'UAC("full"; .reset_passes.held = [1, "x", {id: 2}])'; do
  check "라우터-10: $v 는 리셋권을 지운 판정과 같다" "$(fxdecide "$v | R4")" "$r4del"
done

# 라우터-5b — 대기 선택 자리는 만료가 가장 이른 리셋권의 그룹을 지명한다.
SECOND='UCOPY("full"; "full2") | UAC("full2"; .org_hash = "5555555555555555"
  | .reset_passes.held = [{id: "rp-00000011", kind: "seven_day", expires_at_epoch: 1800500000}]) | FONLY(["full","full2"]) | DL(86400)'
expect "라우터-5b: 만료가 이른 리셋권의 그룹" "$(fxdecide "$SECOND")" ".verdict == \"WAIT\" and .reason == \"no-room\" and .account == null and .until_epoch == null and .group == \"$G_FULL2\" and .reserve.pass_id == \"rp-00000011\" and .reserve.account == null and .cost == $TCOST"
expect "라우터-5b: 만료 동률이면 그룹 id 가 앞선 쪽" "$(fxdecide "$SECOND | UAC(\"full2\"; .reset_passes.held[0].expires_at_epoch = 1800864000)")" ".verdict == \"WAIT\" and .group == \"$G_FULL\" and .reserve.pass_id == \"rp-0000000e\""

# 라우터-6 — 두 창 리셋권.
check "라우터-6: both 는 라우터-4 와 같은 WAIT" "$(r4core "$(fxdecide 'UAC("full"; .reset_passes.held[0].kind = "both") | R4')" | jq -c '.reserve.kind = "seven_day"')" "$(r4core "$r4")"

# 라우터-7 — 5시간 리셋권. 마감은 지금 + e 와 리셋5 + e 사이다.
F7='UAC("full"; .windows.five_hour.utilization = 0.9 | .windows.seven_day.utilization = 0.5 | .reset_passes.held[0].kind = "five_hour") | FONLY(["full"]) | DL(3000)'
expect "라우터-7: 리셋권이 없으면 오늘의 마감 PARK" "$(fxdecide "$F7 | UAC(\"full\"; del(.reset_passes))")" '.verdict == "PARK" and .reason == "deadline" and .ready_at == 1800003600'
expect "라우터-7: 5시간 리셋권의 예비 공급 WAIT" "$(fxdecide "$F7")" '.verdict == "WAIT" and .reason == "no-room" and .account == null and .until_epoch == null and .reserve.kind == "five_hour" and .reserve.account == null'
expect "라우터-7: 주간 0.99 이면 마감 PARK" "$(fxdecide "$F7 | UAC(\"full\"; .windows.seven_day.utilization = 0.99)")" '.verdict == "PARK" and .reason == "deadline" and (has("reserve") | not)'

# 라우터-7b — 그룹 소진.
expect "라우터-7b: 소진 그룹의 예비 공급 WAIT" "$(fxdecide "$EXH | FONLY([\"full\"]) | DL(86400)")" ".verdict == \"WAIT\" and .reason == \"group-exhausted\" and .account == null and .until_epoch == null and .reserve.pass_id == \"rp-0000000e\""

# 눌린 리셋권의 유예. 대기 루프가 표지에서 나르는 기억(`reserve_seen`)을 재질의에
# 싣는다. 보유 목록에서 빠진 리셋권은 파일이 신선하고, 만료 전이고, 그 계정이 보유
# 목록을 싣고, 오늘도 누를 수 있었던 종류일 때만 눌림이다. 기억 없는 입력은 위
# 라우터-5·7 단언 그대로다.
SN='def SP($id; $kind; $exp; $pr): {group: "org:4444444444444444", account: "full", id: $id, kind: $kind, expires_at_epoch: $exp, pressed_at_epoch: $pr};
  def SEEN($xs): REQ({after_wait: true, reserve_seen: $xs});
  def GONE: UAC("full"; .reset_passes.held = []);
  def AGE($s): UAC("full"; .windows.five_hour.observed_at_epoch = ($now - $s) | .windows.seven_day.observed_at_epoch = ($now - $s));'
EL5='SP("rp-0000000e"; "five_hour"; 1800864000; null)'
EL7='SP("rp-0000000e"; "seven_day"; 1800864000; null)'
expect "눌림-1: 기억 없는 재질의는 오늘의 마감 PARK" "$(fxdecide "$SN $F7 | GONE | REQ({after_wait: true})")" \
  '.verdict == "PARK" and .reason == "deadline" and .ready_at == 1800003600'
p2=$(fxdecide "$SN $F7 | GONE | SEEN([$EL5])")
expect "눌림-2: 사용 표시로 빠진 리셋권은 예비 공급 WAIT 를 잇는다" "$p2" \
  ".verdict == \"WAIT\" and .reason == \"no-room\" and .until_epoch == null and .account == null and .reserve.account == null
   and .group == \"$G_FULL\" and .reserve.pass_id == \"rp-0000000e\" and .reserve.pressed_at_epoch == $FX_NOW"
check "눌림-2: 비용은 같은 입력의 보유 지명 봉투와 같다" "$(printf '%s' "$p2" | jq -c .cost)" "$(fxdecide "$F7" | jq -c .cost)"
check "눌림-2: 내보낸 기억에 눌림 표시" "$(printf '%s' "$p2" | jq -c .reserve_seen)" \
  "[{\"group\":\"$G_FULL\",\"account\":\"full\",\"id\":\"rp-0000000e\",\"kind\":\"five_hour\",\"expires_at_epoch\":1800864000,\"pressed_at_epoch\":$FX_NOW}]"
expect "눌림-3: 한 번 눌린 리셋권은 만료가 지나도 눌림" \
  "$(fxdecide "$SN $F7 | GONE | SEEN([SP(\"rp-0000000e\"; \"five_hour\"; 1799999000; 1799990000)])")" \
  '.verdict == "WAIT" and .reserve.pass_id == "rp-0000000e" and .reserve.pressed_at_epoch == 1799990000'
expect "눌림-4: 눌리지 않은 채 만료로 빠지면 마감 PARK" \
  "$(fxdecide "$SN $F7 | GONE | SEEN([SP(\"rp-0000000e\"; \"five_hour\"; $FX_NOW; null)])")" \
  '.verdict == "PARK" and .reason == "deadline" and (has("reserve_seen") | not)'
for v in "REQ({reserve_seen: [$EL5]})" "SEEN([$EL5 | .group = \"$G_FULL2\"])" "SEEN([$EL5]) | UAC(\"full\"; .reset_passes = null)" \
         "SEEN([$EL5 | .account = \"gone\"])" "SEEN([$EL5 | .kind = \"bogus\"])"; do
  expect "눌림-5: $v → 마감 PARK" "$(fxdecide "$SN $F7 | GONE | $v")" '.verdict == "PARK" and .reason == "deadline"'
done
expect "눌림-7: 지금 + 예상 소요가 마감을 넘으면 기억이 있어도 마감 PARK" \
  "$(fxdecide "$SN $F7 | GONE | SEEN([$EL5 | .pressed_at_epoch = 1799999000]) | DL(500)")" '.verdict == "PARK" and .reason == "deadline"'
expect "눌림-8: 만료로 빠진 리셋권은 버리고 만료 전에 빠진 리셋권을 지명한다" \
  "$(fxdecide "$SN $F7 | GONE | SEEN([SP(\"rp-p1\"; \"five_hour\"; $FX_NOW; null), SP(\"rp-p2\"; \"five_hour\"; 1800700000; null)])")" \
  '.verdict == "WAIT" and .reserve.pass_id == "rp-p2" and ([.reserve_seen[].id] == ["rp-p2"])'
expect "눌림-9: 재개 자리도 눌린 리셋권으로 기다린다" "$(fxdecide "$SN R4 | GONE | SEEN([$EL7])")" \
  ".verdict == \"WAIT\" and .reason == \"resume-bound-no-room\" and .account == \"full\" and .reserve.account == \"full\"
   and .until_epoch == null and .reserve.pass_id == \"rp-0000000e\" and .reserve.pressed_at_epoch == $FX_NOW"
base10=$(fxdecide "$SN $F7 | GONE | REQ({after_wait: true})")
for v in 'null' '"s"' '{}' '[1, "x", {id: "rp-0000000e"}, SP("rp-0000000e"; "five_hour"; "1800864000"; null), SP("rp-0000000e"; "five_hour"; 1800864000; "now")]'; do
  check "눌림-10: reserve_seen $v 는 기억 없음과 같다" "$(fxdecide "$SN $F7 | GONE | SEEN($v)")" "$base10"
done
check "눌림-11: 분류는 기억 유무와 무관하다" "$(fxctx "$FX_NOW" "$FXU" "$SN $F7 | GONE | SEEN([$EL5])" | bash "$TR_ROUTE" classify)" \
  "$(fxctx "$FX_NOW" "$FXU" "$SN $F7 | GONE" | bash "$TR_ROUTE" classify)"
expect "눌림-11: 보유 지명 봉투의 reserve 는 기억이 있어도 오늘과 같다" "$(fxdecide "$SN R4 | SEEN([$EL7])")" ".reserve == $R4_RESERVE"
expect "눌림-12: 소진 그룹의 눌린 리셋권 지명은 group-exhausted 로 기다린다" \
  "$(fxdecide "$SN $EXH | FONLY([\"full\"]) | DL(86400) | GONE | SEEN([$EL7])")" \
  ".verdict == \"WAIT\" and .reason == \"group-exhausted\" and .account == null and .reserve.pass_id == \"rp-0000000e\" and .reserve.pressed_at_epoch == $FX_NOW"
expect "눌림-12: 판독이 리셋을 반영하면 GRANT known" \
  "$(fxdecide "$SN $EXH | FONLY([\"full\"]) | DL(86400) | GONE | UAC(\"full\"; .windows.seven_day.utilization = 0 | .exhausted_until_epoch = null)
     | SEEN([$EL7 | .pressed_at_epoch = 1799999000])")" '.verdict == "GRANT" and .admitted_as == "known" and .basis == "after-wait"'
expect "눌림-13: 기억 없는 첫 예비 공급 봉투도 기억을 싣는다" "$(fxdecide "$F7")" \
  ".reserve_seen == [{group: \"$G_FULL\", account: \"full\", id: \"rp-0000000e\", kind: \"five_hour\", expires_at_epoch: 1800864000, pressed_at_epoch: null}]"
expect "눌림-13: 시각 대기에는 기억이 없다" "$r4today" '.verdict == "WAIT" and (has("reserve_seen") | not)'
expect "눌림-13: 마감 PARK 에는 기억이 없다" "$(fxdecide "$F7 | UAC(\"full\"; del(.reset_passes))")" '.verdict == "PARK" and (has("reserve_seen") | not)'
expect "눌림-13: GRANT 에는 기억이 없다" "$(fxdecide '.')" '.verdict == "GRANT" and (has("reserve_seen") | not)'
expect "눌림-14: 판독 나이 1700초면 소진 계정의 눌림 유예가 선다" \
  "$(fxdecide "$SN $EXH | FONLY([\"full\"]) | DL(86400) | GONE | AGE(1700) | SEEN([$EL7])")" '.verdict == "WAIT" and .reserve.pass_id == "rp-0000000e"'
expect "눌림-14: 판독 나이 1801초면 소진 계정의 눌림 유예도 마감 PARK" \
  "$(fxdecide "$SN $EXH | FONLY([\"full\"]) | DL(86400) | GONE | AGE(1801) | SEEN([$EL7 | .pressed_at_epoch = 1799999000])")" \
  '.verdict == "PARK" and .reason == "deadline"'
t15=$(fxdecide "$SN $SECOND | GONE | LEND(\"full\") | SEEN([$EL7 | .pressed_at_epoch = 1799999000])")
expect "눌림-15: 후보에서 빠진 그룹의 눌린 원소는 그대로 남는다" "$t15" \
  ".verdict == \"WAIT\" and .group == \"$G_FULL2\" and ([.reserve_seen[] | select(.id == \"rp-0000000e\") | .pressed_at_epoch] == [1799999000])"
expect "눌림-15: 계정이 돌아온 다음 턴에 눌린 리셋권으로 기다린다" \
  "$(fxdecide "$SN $SECOND | GONE | FONLY([\"full\"]) | SEEN($(printf '%s' "$t15" | jq -c .reserve_seen))")" \
  ".verdict == \"WAIT\" and .group == \"$G_FULL\" and .reserve.pass_id == \"rp-0000000e\" and .reserve.pressed_at_epoch == 1799999000"

# 예비 공급 대기도 그룹 FIFO 에 선다. 대기자(S1)의 대기 항목이 사는 동안 같은 그룹에
# 입장할 수 있는 더 싼 스테이지(S2)는 양보하고, 대기자 자신은 같은 예비 공급 대기를 다시 받는다.
F7F='UAC("full"; .windows.five_hour.utilization = 0.75 | .windows.seven_day.utilization = 0.5 | .reset_passes.held[0].kind = "five_hour") | FONLY(["full"]) | DL(3000)'
CHEAP='.config.c.five_hour.by_kind.review = 0.01 | REQ({lineage: "S2", kind: "review"})'
RWAIT='ITEMS([LR("r1"; "S1"; "full"; "wait"; null; true; 1)])'
expect "FIFO: 대기자의 예비 공급 WAIT" "$(fxdecide "$F7F")" ".verdict == \"WAIT\" and .reason == \"no-room\" and .until_epoch == null and .group == \"$G_FULL\" and .reserve.kind == \"five_hour\""
expect "FIFO: 대기자가 없으면 더 싼 스테이지는 입장한다" "$(fxdecide "$F7F | $CHEAP")" '.verdict == "GRANT" and .account == "full"'
expect "FIFO: 종류 없는 옛 예비 공급 대기자 뒤의 같은 그룹 스테이지는 fifo-yield" "$(fxdecide "$F7F | $CHEAP | $RWAIT")" ".verdict == \"WAIT\" and .reason == \"fifo-yield\" and .group == \"$G_FULL\" and (has(\"reserve\") | not)"
expect "FIFO: 대기자 자신은 예비 공급 대기를 다시 받는다" "$(fxdecide "$F7F | $RWAIT")" ".verdict == \"WAIT\" and .reason == \"no-room\" and .until_epoch == null and .group == \"$G_FULL\" and .reserve.kind == \"five_hour\""

# 라우터-8 — 낡은 파일의 리셋권은 세지 않는다. 스테이지 로그 창은 신선도와 무관하다.
FX_STALE=1800000181
FXU_STALE=$(bash "$TR_ROUTE" usage-read "$FX" "$FX_STALE")
expect "라우터-8: 낡은 파일은 창을 잃는다" "$FXU_STALE" '.fresh == false and all(.accounts[]; has("windows") | not) and any(.accounts[]; has("reset_passes"))'
for f in 'R4' 'DL(86400)'; do
  a=$(fxctx "$FX_STALE" "$FXU_STALE" "$f" | bash "$TR_ROUTE" decide)
  b=$(fxctx "$FX_STALE" "$FXU_STALE" "UAC(\"full\"; del(.reset_passes)) | $f" | bash "$TR_ROUTE" decide)
  check "라우터-8: 낡은 파일에서 $f 는 리셋권을 지운 판정과 같다" "$a" "$b"
done
FRAME='.frames = [{account: "full", observed_at_epoch: $now,
  windows: {five_hour: {u: 0.2, resets_at: 1800003600}, seven_day: {u: 0.99, resets_at: 1800432000}}}]'
expect "라우터-8: 스테이지 로그 창으로 닿아도 낡은 리셋권은 없다" "$(fxctx "$FX_STALE" "$FXU_STALE" "$FRAME | R4" | bash "$TR_ROUTE" decide)" \
  '.verdict == "PARK" and .reason == "deadline" and .ready_at == 1800432000 and (has("reserve") | not)'
# 낡은 파일 한 턴은 눌림 기억이 있어도 오늘처럼 판정한다.
expect "눌림-6: 낡은 파일에서 계정 수준 소진은 눌림 기억이 있어도 마감 PARK" \
  "$(fxctx "$FX_STALE" "$FXU_STALE" "$SN $EXH | FONLY([\"full\"]) | DL(86400) | GONE | SEEN([$EL7 | .pressed_at_epoch = 1799999000])" | bash "$TR_ROUTE" decide)" \
  '.verdict == "PARK" and .reason == "deadline"'
expect "눌림-6: 낡은 파일에서 창만 있는 판독은 미지 입장 GRANT" \
  "$(fxctx "$FX_STALE" "$FXU_STALE" "$SN $F7 | GONE | SEEN([$EL5 | .pressed_at_epoch = 1799999000])" | bash "$TR_ROUTE" decide)" \
  '.verdict == "GRANT" and .admitted_as == "unknown"'

# 버려질 한도의 경계. 그룹 보기를 직접 만들어 rt_w7 만 돈다. 5시간 창이 없는 최소
# 문맥이라 X5 는 「모를 때」 식이고 k_ppm 은 비용비 800/3000 의 266667 이다. r7 3000, 리셋
# 까지 36000초이면 M7 = k × 30000 ≈ 8000.01 이라 리셋권 없는 기본 항은 0 이다. 주간
# 리셋권 항은 max(0, 10000 − M7°(t − (E − now))) 이다 — 만료가 리셋7 − 1 이면 남은 1초의
# X5° = 20000 이라 4667, 만료가 지금 + 1 이면 남은 35999초의 X5° = 30000 이라 2000 이다.
# both 리셋권은 5시간 리셋권 수 p5 에도 들어 X5° 에 10000 을 더한다.
tr_w7u() {
  # tr_w7u <상태> <u_bp> <리셋7> <리셋권 JSON 배열>
  ( . "$TR_ROUTE"
    jq -n --argjson now "$FX_NOW" --argjson cap "$TCAP" --argjson cost "$TCOST" --arg st "$1" \
      --argjson u "$2" --argjson r "$3" --argjson ps "$4" \
      "$(route__jq_lib)"' rt_w7({now: $now, config: {cap_bp: $cap}};
        {windows: {seven_day: {state: $st, u_bp: $u, resets_at: $r}}, sigma: {seven_day: 0}, passes: $ps}; $cost)' )
}
tr_p() { printf '[{"id":"p","kind":"%s","expires_at_epoch":%s}]' "$1" "$2"; }
R7B=$((FX_NOW + 36000))
check "W7 경계: 리셋권 없음" "$(tr_w7u known 7000 "$R7B" '[]')" 0
check "W7 경계: 만료 = 리셋7 은 리셋권 없는 값" "$(tr_w7u known 7000 "$R7B" "$(tr_p seven_day "$R7B")")" 0
check "W7 경계: 만료 = 리셋7 − 1 은 항을 켠다" "$(tr_w7u known 7000 "$R7B" "$(tr_p seven_day $((R7B - 1)))")" 4667
check "W7 경계: 만료 = 지금 + 1 은 항을 켠다" "$(tr_w7u known 7000 "$R7B" "$(tr_p seven_day $((FX_NOW + 1)))")" 2000
check "W7 경계: 만료된 리셋권은 리셋권 없는 값" "$(tr_w7u known 7000 "$R7B" "$(tr_p seven_day "$FX_NOW")")" 0
check "W7 경계: five_hour 는 리셋권 없는 값" "$(tr_w7u known 7000 "$R7B" "$(tr_p five_hour $((R7B - 1)))")" 0
check "W7 경계: unknown 은 리셋권 없는 값" "$(tr_w7u known 7000 "$R7B" "$(tr_p unknown $((R7B - 1)))")" 0
check "W7 경계: both 는 항을 켜고 p5 에도 든다" "$(tr_w7u known 7000 "$R7B" "$(tr_p both $((R7B - 1)))")" 2000
check "W7 경계: 리셋7 = 지금이면 0" "$(tr_w7u known 7000 "$FX_NOW" "$(tr_p seven_day "$FX_NOW")")" 0
check "W7 경계: 리셋이 지난 창은 0" "$(tr_w7u reset_elapsed 0 "$FX_NOW" '[]')" 0
check "W7 경계: 주간을 모르면 0" "$(tr_w7u unknown null null '[]')" 0
check "W7 경계: 라우터-2 의 late 행" "$(tr_w7u known 1000 $((FX_NOW + 155000)) "$(tr_p seven_day $((FX_NOW + 154999)))")" 4667
check "W7 경계: 5시간 창이 unlimited 이면 0" \
  "$( ( . "$TR_ROUTE"
      jq -n --argjson now "$FX_NOW" --argjson cap "$TCAP" --argjson cost "$TCOST" \
        "$(route__jq_lib)"' rt_w7({now: $now, config: {cap_bp: $cap}};
          {windows: {five_hour: {state: "unlimited", u_bp: 0, resets_at: null}, seven_day: {state: "known", u_bp: 1000, resets_at: ($now + 3600)}},
           sigma: {seven_day: 0}, passes: []}; $cost)' ) )" 0

# 최대 소진량 M7 의 재료와 소진량. tr_m7 은 rt_m7 을, tr_m7b 는 rt_m7_burn 을 직접 돈다.
tr_m7() {
  # tr_m7 <문맥 JSON> <그룹 보기 JSON> <비용 JSON>
  local c=$1 g=$2 cost=$3
  ( . "$TR_ROUTE"; jq -n -c --argjson c "$c" --argjson G "$g" --argjson cost "$cost" "$(route__jq_lib)"' rt_m7($c; $G; $cost)' )
}
tr_m7b() {
  # tr_m7b <m7 JSON> <초>
  local m=$1 t=$2
  ( . "$TR_ROUTE"; jq -n -c --argjson m "$m" --argjson t "$t" "$(route__jq_lib)"' rt_m7_burn($m; $t)' )
}
# tr_g5 <5시간 창 jq 식> [리셋권 jq 식] — 5시간 창만 둔 그룹 보기. 식 안의 `$now` 는
# FX_NOW 다. JSON 을 jq 로 만들어, 큰따옴표 명령 치환 안에 이스케이프한 따옴표와 쉼표를
# 두지 않는다 — bash 3.2 는 그 쉼표에서 중괄호 확장을 해 인자를 쪼갠다.
tr_g5() { jq -nc --argjson now "$FX_NOW" "{group: \"g\", windows: {five_hour: ($1)}, passes: (${2:-[]})}"; }
# tr_m7c [config.c jq 식] — FX_NOW·TCAP 만 둔 최소 문맥.
tr_m7c() {
  local e='{}'
  [ $# -eq 0 ] || e=$1
  jq -nc --argjson now "$FX_NOW" --argjson cap "$TCAP" "{now: \$now, config: ({cap_bp: \$cap} + ($e))}"
}
M7C=$(tr_m7c)
G5U=$(tr_g5 '{state: "unknown", u_bp: null, resets_at: null}')
check "M7: 5시간 창 unknown 은 u5·t5 null" "$(tr_m7 "$M7C" "$G5U" "$TCOST")" \
  '{"k_ppm":266667,"u5_bp":null,"t5_s":null,"p5":0}'
check "M7: 5시간 창이 없는 그룹 보기도 u5·t5 null" "$(tr_m7 "$M7C" '{"group":"g","windows":{}}' "$TCOST")" \
  '{"k_ppm":266667,"u5_bp":null,"t5_s":null,"p5":0}'
G5=$(tr_g5 '{state: "reset_elapsed", u_bp: 0, resets_at: ($now - 10)}')
check "M7: reset_elapsed 는 지금 쓰는 창이 없다" "$(tr_m7 "$M7C" "$G5" "$TCOST")" \
  '{"k_ppm":266667,"u5_bp":0,"t5_s":0,"p5":0}'
G5=$(tr_g5 '{state: "known", u_bp: 3000, resets_at: $now}')
check "M7: 창 리셋이 지금인 known 도 지금 쓰는 창이 없다" "$(tr_m7 "$M7C" "$G5" "$TCOST")" \
  '{"k_ppm":266667,"u5_bp":0,"t5_s":0,"p5":0}'
G5=$(tr_g5 '{state: "known", u_bp: 2500, resets_at: ($now + 7200)}')
check "M7: known 은 사용률과 창 리셋까지 남은 초" "$(tr_m7 "$M7C" "$G5" "$TCOST")" \
  '{"k_ppm":266667,"u5_bp":2500,"t5_s":7200,"p5":0}'
G5=$(tr_g5 '{state: "unlimited", u_bp: 0, resets_at: null}')
check "M7: unlimited 는 null" "$(tr_m7 "$M7C" "$G5" "$TCOST")" "null"
G5=$(tr_g5 '{state: "unknown", u_bp: null, resets_at: null}' \
  '[{id: "p1", kind: "five_hour", expires_at_epoch: ($now + 100)}, {id: "p2", kind: "both", expires_at_epoch: ($now + 100)},
    {id: "p3", kind: "five_hour", expires_at_epoch: $now}, {id: "p4", kind: "seven_day", expires_at_epoch: ($now + 100)}]')
check "M7: p5 는 만료되지 않은 five_hour·both 리셋권만 센다" "$(tr_m7 "$M7C" "$G5" "$TCOST" | jq -c .p5)" 2
# k 는 셀 수 있는 세 값 가운데 최댓값이다. 각 문맥에서 한 값만 가장 크다.
G5=$(tr_g5 '{state: "unknown"}')
C5=$(tr_m7c '{c: {five_hour: {default: 0.3}, seven_day: {default: 0.08}}}')
check "M7: 요청 종류 비용비가 가장 크면 그 값(1000/2000)" \
  "$(tr_m7 "$C5" "$G5" '{"five_hour":{"bp":2000},"seven_day":{"bp":1000}}' | jq -c .k_ppm)" 500000
C5=$(tr_m7c '{c: {five_hour: {default: 0.5}, seven_day: {default: 0.375}}}')
check "M7: 출하 기본 비용비가 가장 크면 그 값(0.375/0.5)" "$(tr_m7 "$C5" "$G5" "$TCOST" | jq -c .k_ppm)" 750000
# 실측 표본은 계정 a(acct:a)의 것이고 Σd7 / Σd5 = 1.35 / 2.7 = 0.5 다. 판독 끝값이 1 을
# 넘으면 표본이 형 검사에서 빠지므로 증가량은 5시간 0.9, 주간 0.45 로 둔다.
M7R=$(ctx "$RHO_JQ RHO([range(0; 3) | RSMP(.; 0.9; 0.45)])")
check "M7: 그 그룹의 실측 합 비율이 가장 크면 그 값(약 0.5)" \
  "$(tr_m7 "$M7R" '{"group":"acct:a","windows":{"five_hour":{"state":"unknown"}}}' "$TCOST" | jq -r '(.k_ppm - 500000 | fabs) <= 1')" "true"
check "M7: 다른 그룹의 실측 표본은 k 에 들지 않는다" \
  "$(tr_m7 "$M7R" '{"group":"acct:b","windows":{"five_hour":{"state":"unknown"}}}' "$TCOST" | jq -c .k_ppm)" 266667
# 그룹별 실측 비율 표. 계정 a 표본 셋(0.45/0.9)과 계정 b 표본 넷(0.45/0.6, 합 2.4 로 최소
# 질량 위)을 함께 두면 표는 두 그룹을 담고, 각 값은 그 그룹에 대해 rt_rho_measured 를 직접
# 돈 값과 같다. 입장 판정과 관측 줄은 이 표로 M7 을 세므로, 표로 센 rt_m7r 도 rt_m7 과 같아야 한다.
M7G_SMP='RHO([range(0; 3) | RSMP(.; 0.9; 0.45)] + [range(3; 7) | RSMP(.; 0.6; 0.45) | .account = "b"])'
M7G=$(ctx "$RHO_JQ $M7G_SMP")
check "M7: 그룹별 실측 비율 표는 그룹마다 rt_rho_measured 와 같다" \
  "$( ( . "$TR_ROUTE"; jq -n -c --argjson c "$M7G" "$(route__jq_lib)"' rt_rho_groups($c) as $rg
        | [($rg | keys), ([$rg[]] == [rt_rho_measured($c; "acct:a"), rt_rho_measured($c; "acct:b")]), ($rg["acct:b"] > $rg["acct:a"])]' ) )" \
  '[["acct:a","acct:b"],true,true]'
check "M7: 표로 센 rt_m7r 은 그룹마다 rt_m7 과 같다" \
  "$( ( . "$TR_ROUTE"; jq -n -c --argjson c "$M7G" "$(route__jq_lib)"' rt_rho_groups($c) as $rg
        | [("acct:a", "acct:b", "acct:z") as $g | {group: $g, windows: {five_hour: {state: "unknown"}}} as $G
           | (rt_m7r($c; $G; {}; rt_rho_pick($rg; $c; $g)) == rt_m7($c; $G; {}))] | all' ) )" "true"
check "M7: 표본 설정이 없는 문맥의 표는 비고 그룹 비율은 null" \
  "$( ( . "$TR_ROUTE"; jq -n -c --argjson c "$M7C" "$(route__jq_lib)"' rt_rho_groups($c) as $rg | [$rg, rt_rho_pick($rg; $c; "acct:a")]' ) )" '[{},null]'
check "M7: 셀 수 있는 비용비가 없으면 null" \
  "$(tr_m7 "$M7C" "$G5" '{"five_hour":{"bp":0},"seven_day":{"bp":800}}')" "null"
check "M7: 형이 틀린 비용과 그룹 보기에도 오류 없이 null" "$(tr_m7 "$M7C" '"x"' '"y"' 2>&1)" "null"
# X5 의 세 경우. k_ppm 1000000(k = 1)이라 소진량이 X5 그대로다.
check "M7 소진: 모를 때 36000초는 창 하나와 새 창 둘" "$(tr_m7b '{"k_ppm":1000000,"u5_bp":null,"t5_s":null,"p5":0}' 36000)" 30000
check "M7 소진: 모를 때 36001초는 새 창 셋" "$(tr_m7b '{"k_ppm":1000000,"u5_bp":null,"t5_s":null,"p5":0}' 36001)" 40000
check "M7 소진: 모를 때 음수 초는 지금 창 하나" "$(tr_m7b '{"k_ppm":1000000,"u5_bp":null,"t5_s":null,"p5":0}' -5)" 10000
check "M7 소진: 지금 쓰는 창이 없으면 새 창 수만" "$(tr_m7b '{"k_ppm":1000000,"u5_bp":0,"t5_s":0,"p5":0}' 36000)" 20000
check "M7 소진: known 은 창 리셋 전이면 남은 몫만" "$(tr_m7b '{"k_ppm":1000000,"u5_bp":2500,"t5_s":7200,"p5":0}' 3600)" 7500
check "M7 소진: known 은 창 리셋 뒤 새 창 수를 더한다" "$(tr_m7b '{"k_ppm":1000000,"u5_bp":2500,"t5_s":7200,"p5":0}' 25201)" 27500
check "M7 소진: 5시간 리셋권 하나가 10000 을 더한다" "$(tr_m7b '{"k_ppm":1000000,"u5_bp":null,"t5_s":null,"p5":1}' 36000)" 40000
check "M7 소진: k_ppm 500000 은 X5 의 절반" "$(tr_m7b '{"k_ppm":500000,"u5_bp":2500,"t5_s":7200,"p5":1}' 25201)" 18750

# 예비 공급 대기의 원장 행 — 비용 칸이 있는 마감 없는 행을 계열 검사가 받는다.
for row in "-:no-room" "full:resume-bound-no-room" "full:resume-bound-exhausted" "-:group-exhausted"; do
  rc=0
  tr_in_run "$TR_RUN_SH" run_ledger_series_check stage-wait 계보=S1 "그룹=$G_FULL" "계정=${row%%:*}" 까지=- \
    비용=0.3000/0.0800 '비용 출처=default/default' "근거=${row#*:}" 호스트=- '기록 시각=2026-11-14T00:00:00Z' \
    2>"$WORK/series.err" || rc=$?
  check "원장 검사: 마감 없는 stage-wait 계정=${row%%:*} 근거=${row#*:}" "$rc" 0
done

# 이관 고정의 차용 대기 행 — 계정 칸에 기증자를 싣고 비용 두 칸은 `-` 다. 계정이 `-` 이면
# 짝 규칙이 거부한다.
tr_pb() {  # tr_pb <계정 칸> — 계열 검사의 rc
  local rc=0
  tr_in_run "$TR_RUN_SH" run_ledger_series_check stage-wait 계보=S1 "그룹=$G_FULL" "계정=$1" 까지=- \
    비용=- '비용 출처=-' 근거=pinned-borrowed 호스트=- '기록 시각=2026-11-14T00:00:00Z' \
    2>"$WORK/series.err" || rc=$?
  printf '%s' "$rc"
}
check "원장 검사: pinned-borrowed stage-wait 는 기증자 계정과 비용 없음을 받는다" "$(tr_pb a)" 0
check "원장 검사: pinned-borrowed stage-wait 의 계정=- 는 거부한다" \
  "$( [ "$(tr_pb -)" != 0 ] && printf 거부 || printf 통과)" 거부
check "원장 검사: 계정 칸 거부 문면은 차용 대기를 함께 밝힌다" \
  "$(tr_pb - >/dev/null; grep -c -F '재개 구속 원인이나 차용 대기일 때만 값' "$WORK/series.err")" 1

# 호스트 보류 대기의 원장 행 — 그룹·계정·까지·비용이 모두 `-` 이고 호스트 칸이 포화 표본을
# 싣는다. 호스트 칸의 꼴이 어긋나거나 기록 시각이 없으면 계열 검사가 거부한다.
tr_hw() {  # tr_hw <호스트 칸> <기록 시각 칸> — 계열 검사의 rc
  local rc=0
  tr_in_run "$TR_RUN_SH" run_ledger_series_check stage-wait 계보=S1 그룹=- 계정=- 까지=- 비용=- '비용 출처=-' \
    근거=host-saturated "$1" ${2:+"$2"} 2>"$WORK/series.err" || rc=$?
  printf '%s' "$rc"
}
check "원장 검사: host-saturated stage-wait 는 포화 표본을 싣는다" \
  "$(tr_hw '호스트=포화 ratio=1350 ncpu=8 표본=2026-11-14T00:00:00Z' '기록 시각=2026-11-14T00:00:05Z')" 0
check "원장 검사: 호스트 칸의 꼴이 어긋나면 거부한다" \
  "$( [ "$(tr_hw '호스트=포화 1350' '기록 시각=2026-11-14T00:00:05Z')" != 0 ] && printf 거부 || printf 통과)" 거부
check "원장 검사: 기록 시각 칸이 없으면 거부한다" \
  "$( [ "$(tr_hw '호스트=-' '')" != 0 ] && printf 거부 || printf 통과)" 거부

# ===========================================================================
# 대여. 대화형으로 예약된 cc 가 `interactive_lending: "auto"` 로 등록되면 발행된 대여
# 결정이 열려 있고 단단한 검사를 모두 통과할 때만 무인 단계가 그 계정에 든다. 주입
# 예약은 5시간 TR5(3000), 주간 TR7(2400) 이고, cc 의 두 창은 0.1 이다.
# ===========================================================================
LJ='def CCA: A("cc") + {interactive_reserved: true, unattended: "disabled", interactive_lending: "auto"};
  def DEC: {state: "open", mode: "auto", evaluated_at_epoch: ($now - 30), net_armed: true, donor_ready: true,
            resets_at_epoch: ($now + 86400), ceiling_bp: 9000};
  def CCX(f): .usage.accounts |= map(if .id == "cc" then f else . end);
  def CCD(f): CCX(.lending |= f);
  def LB0($ua): .inventory.accounts = [A("a"), CCA] | USE([UA("a"; $ua; 0.1), UA("cc"; 0.1; 0.1) + {lending: DEC}])
    | .borrow = {state: "none"};
  def OPEN: LB0(0.1);
  def UBLK: LB0(0.9);
  def CL: CCD(.state = "closed");
  def PIN: .seat.lane = "cc";
  def RP: CCX(.reset_passes = {held: [{id: "rp-cc", kind: "five_hour", expires_at_epoch: ($now + 864000)}]});
  def DL1: .deadline = {deadline_epoch: ($now + 100), expected_duration_s: 600};
  def LIVE($acct; $l): ITEMS([LG("r1"; "S1"; $acct; $l)]);
  def RSM($b): REQ({event: "resume", bound_account: $b});
  def SHIFT: REQ({kind: "shift", lineage: "shift#1"});'
lwhy() { classify "$LJ $1" | jq -r '[.accounts[] | select(.id == "cc") | .lend.why] | .[0] | tostring'; }
NOTCC='(.verdict == "GRANT" and .account == "cc") | not'
# 고정 행이 막힌 PARK 의 술어. 이유, 계정, 철자로 적은 원인을 함께 본다.
plb() { printf '.verdict == "PARK" and .reason == "pinned-lend-blocked" and .account == "cc" and .why == "%s"' "$1"; }
ppb() { printf '.verdict == "PARK" and .reason == "pinned-publish-blocked" and .account == "p" and .why == "%s"' "$1"; }

# 입장 술어.
expect "대여-입장: 열림·u 여유 → u 먼저" "$(decide "$LJ OPEN")" '.verdict == "GRANT" and .account == "a"'
expect "대여-입장: u 의 주간이 cc 보다 차도 u 먼저" "$(decide "$LJ OPEN | USE([UA(\"a\"; 0.1; 0.5), UA(\"cc\"; 0.1; 0.0) + {lending: DEC}])")" \
  '.verdict == "GRANT" and .account == "a"'
expect "대여-입장: u 모두 막힘 → 첫 요청 후보 cc 에 GRANT" "$(decide "$LJ UBLK")" \
  '.verdict == "GRANT" and .account == "cc" and .basis == "first" and .admitted_as == "known"'
check "대여-입장: 열린 cc 의 사유 없음" "$(lwhy UBLK)" null
for row in \
  'no-decision|CCX(del(.lending))' \
  'closed|CL' \
  'decision-stale|CCD(.evaluated_at_epoch = ($now - 181))' \
  'net-disarmed|CCD(.net_armed = false)' \
  'no-donor|CCD(.donor_ready = false)' \
  'window-stale|CCX(.windows.seven_day.observed_at_epoch = ($now - 301))' \
  'resets-drift|CCD(.resets_at_epoch = ($now + 86521))' \
  'borrow|.borrow = {state: "absent"}' \
  'borrow|.borrow = BRW("intent"; "zz"; "/h/.claude-zz")' \
  'ceiling|CCD(.ceiling_bp = 3399)' \
  'five-hour-cap|CCX(.windows.five_hour.utilization = 0.21)' \
  'five-hour-cap|CCX(.windows.five_hour.utilization = 0.9)' \
  'window-unknown|CCX(.windows.five_hour.utilization = null)' \
  'five-hour-cap|CCD(.mode = "open") | CCX(.windows.five_hour.utilization = 0.21)' \
  'no-donor|CCD(.mode = "open" | .donor_ready = false)' \
  'net-disarmed|CCD(.mode = "open" | .net_armed = false)'; do
  why=${row%%|*} f=${row#*|}
  expect "대여-입장: $f → GRANT cc 아님" "$(decide "$LJ UBLK | $f")" "$NOTCC"
  check "대여-입장: $f → 사유 $why" "$(lwhy "UBLK | $f")" "$why"
done
for f in 'CCD(.evaluated_at_epoch = ($now - 180))' 'CCX(.windows.seven_day.observed_at_epoch = ($now - 300))' \
         'CCD(.resets_at_epoch = ($now + 86520))' 'CCD(.ceiling_bp = 3400)' 'CCX(.windows.five_hour.utilization = 0.2)'; do
  expect "대여-입장: 경계 $f → GRANT cc" "$(decide "$LJ UBLK | $f")" '.verdict == "GRANT" and .account == "cc"'
done
GR='.inventory.accounts = [A("a"), A("b"), CCA] | .borrow = {state: "none"}
  | USE([UA("a"; 0.1; 0.1) + {org_hash: "h"}, UA("b"; 0.5; 0.5), UA("cc"; 0.1; 0.1) + {org_hash: "h", lending: DEC}])'
expect "대여-입장: cc 홈 그룹의 다른 계정은 group-reserved" "$(classify "$LJ $GR")" '[.accounts[] | select(.id == "a") | .group_reserved] == [true]'
expect "대여-입장: cc 홈 그룹의 다른 계정은 고르지 않는다" "$(decide "$LJ $GR")" '.verdict == "GRANT" and .account == "b"'
expect "대여-입장: 등록 안 된 행의 보기는 대여 칸이 없다" "$(classify "$LJ UBLK")" \
  '[.accounts[] | select(.id == "a") | has("lend_enrolled") or has("lend")] == [false]'
# 여유를 보는 양보는 대여 등록 행에서 대여 검사도 다시 돌린다. cc 의 두 창은 0.1 이라
# 단단한 한도 10000 은 implement 둘(5시간 1000 + TR5 + TR5)을 담지만 5시간 5000 은 못
# 담는다. 주간만 쓰는 review 대기자(5시간 0, 주간 TR7)는 5시간을 통과하고, 대여 상한이
# 1000 + TR7 + TR7 보다 낮으면 막힌다. cc 에 고정된 요청은 막힌 원인을 PARK 에 싣으므로
# 그 원인이 FIFO(`fifo`)인지 대여 검사인지를 가릴 수 있다.
LKW='def WK($k; $seq): LR("r2"; "S7"; "cc"; "wait"; null; true; $seq) + {stage_kind: $k};
  def RV: .config.k.review = {five_hour: 0, seven_day: 3};'
out=$(decide "$LJ $LKW UBLK | PIN | ITEMS([WK(\"implement\"; 1)])")
expect "대여-양보: 단단한 한도는 둘을 담아도 5시간 5000 이 못 담으면 FIFO 로 막힌다" "$out" "$(plb fifo)"
expect "대여-양보: 앞선 대기자가 없으면 고정된 cc 에 GRANT" "$(decide "$LJ $LKW UBLK | PIN")" \
  '.verdict == "GRANT" and .account == "cc"'
out=$(decide "$LJ $LKW UBLK | PIN | RV | ITEMS([WK(\"review\"; 1)])")
expect "대여-양보: 대여 상한이 둘을 담으면 GRANT cc" "$out" '.verdict == "GRANT" and .account == "cc"'
out=$(decide "$LJ $LKW UBLK | PIN | RV | CCD(.ceiling_bp = $((1000 + TR7 + TR7 - 1))) | ITEMS([WK(\"review\"; 1)])")
expect "대여-양보: 단단한 한도는 둘을 담아도 대여 상한이 못 담으면 FIFO 로 막힌다" "$out" "$(plb fifo)"
expect "대여-양보: 같은 상한에서 앞선 대기자가 없으면 GRANT cc" \
  "$(decide "$LJ $LKW UBLK | PIN | RV | CCD(.ceiling_bp = $((1000 + TR7 + TR7 - 1)))")" \
  '.verdict == "GRANT" and .account == "cc"'
out=$(decide "$LJ $LKW UBLK | ITEMS([WK(\"implement\"; 1)])")
expect "대여-양보: 고정 없는 요청도 FIFO 로 막힌 대여 행에 들지 않는다" "$out" '.verdict == "WAIT"'

# 쉼에서도 대여 층이 맨 앞 키다. 대여 행의 r7 은 10000 대신 대여 상한을 둔
# ceiling_bp − ueff7 − σ7 이다 — cc 는 9000 − 1000 = 8000, 상한 3400 이면 2400.
expect "대여-쉼: 열림·u 여유 → u 먼저" "$(decide "$LJ del(.phase) | OPEN")" '.verdict == "GRANT" and .account == "a"'
expect "대여-쉼: u 모두 막힘 → cc 의 r7 은 상한에서 센다" "$(decide "$LJ del(.phase) | UBLK")" \
  '.verdict == "GRANT" and .account == "cc" and .order.phase == "rest" and .order.r7_bp == 8000 and .order.tier == "above"'
expect "대여-쉼: 상한이 낮으면 cc 는 문턱 아래 층이다" "$(decide "$LJ del(.phase) | UBLK | CCD(.ceiling_bp = 3400)")" \
  '.verdict == "GRANT" and .account == "cc" and .order.r7_bp == 2400 and .order.tier == "below"'

# 둘째 요청과 잠금 아래 재검사.
expect "대여-재검사: 첫 대여 임대가 있으면 둘째 요청은 cc 아님(u 막힘 → WAIT)" "$(decide "$LJ UBLK | LIVE(\"cc\"; true) | REQ({run_id: \"r2\"})")" \
  '.verdict == "WAIT"'
check "대여-재검사: 둘째 요청의 사유" "$(lwhy "UBLK | LIVE(\"cc\"; true) | REQ({run_id: \"r2\"})")" five-hour-cap
expect "대여-재검사: 첫 대여 임대가 있어도 u 여유면 u" "$(decide "$LJ OPEN | LIVE(\"cc\"; true) | REQ({run_id: \"r2\"})")" \
  '.verdict == "GRANT" and .account == "a"'
pexpect "대여-재검사: 고정된 둘째 요청 → PARK pinned-lend-blocked(five-hour-cap)" \
  "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; true) | REQ({run_id: \"r2\"})")" "$(plb five-hour-cap)"
pexpect "대여-재검사: 고정된 둘째 요청의 기한 지남 → 기한 판정 전에 PARK pinned-lend-blocked" \
  "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; true) | REQ({run_id: \"r2\"}) | CCX(.windows.five_hour.utilization = 0.9) | DL1")" \
  "$(plb five-hour-cap)"
LEND_INJ="$WORK/lend-inj"
put_lease "$LEND_INJ" r2 S1 grant cc "$RES_JSON" "$TR_HOLDER" "$TR_HOLDER_FP" 1 n-inj
INJ="cp '$LEND_INJ/$(tr_key r2 S1).lease' \"\$1/\""
i=0
for f in 'UBLK' 'UBLK | PIN' 'UBLK | PIN | SHIFT'; do
  i=$((i + 1))
  d=$(tnew "lend-reval-$i")
  BP=$(lb_bp "lend-reval-$i")
  lb_rec "$BP" none a
  out=$(lbx "$d" "$BP" "$LJ $f" ":")
  expect "대여-재검사: 끼어든 임대 없음 $f → GRANT cc" "$out" '.verdict == "GRANT" and .account == "cc"'
  d=$(tnew "lend-reval-inj-$i")
  out=$(lbx "$d" "$BP" "$LJ $f" "$INJ")
  expect "대여-재검사: 쓰기 뒤 끼어든 대여 임대 $f → WAIT lease-contention" "$out" "$WAITC"
  check "대여-재검사: 되돌린 뒤 끼어든 임대만 남는다 $f" "$(count_files "$d")" 1
done
d=$(tnew lend-reval-shift-unpinned)
BP=$(lb_bp lend-reval-shift-unpinned)
lb_rec "$BP" none a
expect "대여-재검사: 고정 없는 교대의 되돌림은 좌석" "$(lbx "$d" "$BP" "$LJ UBLK | SHIFT" "$INJ")" '.verdict == "GRANT" and .basis == "shift-seat-fallback"'

# 차용 경합.
d=$(tnew lend-brw)
BP=$(lb_bp lend-brw)
lb_rec "$BP" none a
out=$(lbx "$d" "$BP" "$LJ UBLK" "cp '$LB/intent-b.json' '$BP'")
expect "대여-차용: 쓰기 뒤 차용 기록이 none 아님 → 새 대여 쓰기 WAIT lease-contention" "$out" "$WAITC"
check "대여-차용: 되돌린 뒤 임대 없음" "$(count_files "$d")" 0
d=$(tnew lend-brw-u)
BP=$(lb_bp lend-brw-u)
lb_rec "$BP" none a
expect "대여-차용: 같은 재판독에서 u 계정 쓰기는 진행" "$(lbx "$d" "$BP" "$LJ OPEN" "cp '$LB/intent-b.json' '$BP'")" '.verdict == "GRANT" and .account == "a"'
d=$(tnew lend-brw-absent)
expect "대여-차용: 차용 기록 파일이 없으면 새 대여 쓰기는 되돌린다" "$(txn "$d" "$LJ UBLK")" "$WAITC"
check "대여-차용: 기록 부재의 되돌림 뒤 임대 없음" "$(count_files "$d")" 0
i=0
for f in 'REQ({nonce: "n-r1-S1"})|같은 nonce 유지' '.|nonce 없는 멱등 재부여'; do
  i=$((i + 1))
  d=$(tnew "lend-brw-hold-$i")
  live_lease "$d" r1 S1 cc
  BP=$(lb_bp lend-brw-hold)
  lb_rec "$BP" none a
  out=$(lbx "$d" "$BP" "$LJ UBLK | ${f%%|*}" "cp '$LB/intent-b.json' '$BP'")
  expect "대여-차용: ${f#*|} 는 차용 기록이 바뀌어도 GRANT" "$out" '.verdict == "GRANT" and .account == "cc" and .nonce == "n-r1-S1"'
  check "대여-차용: ${f#*|} 뒤 임대 유지" "$(count_files "$d")" 1
done

# 닫힌 뒤의 유지와 재개.
for f in 'REQ({event: "crash-retry"})|sticky' 'REQ({event: "hollow-retry"})|sticky' 'REQ({nonce: "n-r1-S1"})|first' \
         '.|first' 'REQ({event: "resume"})|resume-bound'; do
  expect "대여-유지: 닫힘 + 살아 있는 cc 임대의 ${f%|*} → GRANT cc" "$(decide "$LJ UBLK | CL | LIVE(\"cc\"; true) | ${f%|*}")" \
    ".verdict == \"GRANT\" and .account == \"cc\" and .basis == \"${f#*|}\""
done
expect "대여-유지: 닫힘 + 죽은 cc 임대의 resume → PARK resume-bound-ineligible, 리셋권 대기 없음" \
  "$(decide "$LJ UBLK | CL | RP | LIVE(\"cc\"; false) | RSM(\"cc\") | DL1")" \
  '.verdict == "PARK" and .reason == "resume-bound-ineligible" and (.recovery | contains("대여 닫힘(closed)")) and (has("reserve") | not)'
expect "대여-유지: 열림 + 죽은 cc 임대의 resume → GRANT resume-bound" "$(decide "$LJ UBLK | LIVE(\"cc\"; false) | RSM(\"cc\")")" \
  '.verdict == "GRANT" and .account == "cc" and .basis == "resume-bound"'
expect "대여-유지: 닫힘 + 죽은 cc 임대의 crash-retry 는 cc 재입장 아님" "$(decide "$LJ UBLK | CL | LIVE(\"cc\"; false) | REQ({event: \"crash-retry\"})")" "$NOTCC"
# 소진된 cc 의 대여 유지 거부. 살아 있는 cc 대여 임대가 있어도 cc 의 주간 창이 소진되면
# 네 유지 경로 모두 cc 를 잇지 않고, u 계정 여유가 있는 문맥이라 u 계정으로 재배정된다.
# 문맥은 사례마다 여기서 모두 만들고, 소진 전제와 술어 자체도 이 자리에서 확인한다.
XC='CCX(.windows.seven_day.utilization = 1.0)'
check "대여-유지 소진: 전제 — cc 의 분류는 X" \
  "$(classify "$LJ OPEN | LIVE(\"cc\"; true) | $XC" | jq -c '[.accounts[] | select(.id == "cc") | .class]')" '["X"]'
for st in 'OPEN|열림' 'OPEN | CL|닫힘'; do
  check "대여-유지 소진: ${st##*|} 의 rt_lend_hold_ok 는 거짓" \
    "$(classify "$LJ ${st%|*} | LIVE(\"cc\"; true) | $XC" \
       | ( . "$TR_ROUTE"; jq -c "$(route__jq_lib)"' [.accounts[] | select(.id == "cc") | rt_lend_hold_ok(.)]' ))" '[false]'
  check "대여-유지 소진 대조: ${st##*|} 의 소진 아닌 cc 는 rt_lend_hold_ok 참" \
    "$(classify "$LJ ${st%|*} | LIVE(\"cc\"; true)" \
       | ( . "$TR_ROUTE"; jq -c "$(route__jq_lib)"' [.accounts[] | select(.id == "cc") | rt_lend_hold_ok(.)]' ))" '[true]'
  for f in 'REQ({event: "crash-retry"})|sticky' 'REQ({event: "hollow-retry"})|sticky' 'REQ({nonce: "n-r1-S1"})|first' '.|first'; do
    expect "대여-유지 소진: ${st##*|} + 살아 있는 cc 임대의 ${f%|*} → u 재배정" \
      "$(decide "$LJ ${st%|*} | LIVE(\"cc\"; true) | $XC | ${f%|*}")" '.verdict == "GRANT" and .account == "a"'
    expect "대여-유지 소진 대조: ${st##*|} + 소진 아닌 cc 임대의 ${f%|*} → GRANT cc" \
      "$(decide "$LJ ${st%|*} | LIVE(\"cc\"; true) | ${f%|*}")" ".verdict == \"GRANT\" and .account == \"cc\" and .basis == \"${f#*|}\""
  done
done

# 대여 좌석 고정.
pexpect "대여-고정: 열림 → GRANT cc" "$(decide "$LJ UBLK | PIN")" '.verdict == "GRANT" and .account == "cc"'
pexpect "대여-고정: u 여유 → GRANT u 아님" "$(decide "$LJ OPEN | PIN")" '.verdict == "GRANT" and .account == "cc"'
out=$(decide "$LJ OPEN | PIN | CL")
pexpect "대여-고정: 닫힘 → PARK pinned-lend-blocked(closed)" "$out" "$(plb closed)"
expect "대여-고정: 닫힘 PARK 의 안내는 계정과 원인을 담는다" "$out" '(.recovery | contains("cc")) and (.recovery | contains("closed"))'
expect "대여-고정: 닫힘 PARK 은 대기 끝 시각을 싣지 않는다" "$out" 'has("ready_at") | not'
out=$(decide "$LJ OPEN | PIN | .borrow = BRW(\"borrowed\"; \"zz\"; \"/h/.claude-zz\")")
pexpect "대여-고정 + 차용 중 → PARK pinned-lend-blocked(borrow)" "$out" "$(plb borrow)"
pexpect "대여-고정: 기한 지남 → 기한 판정 전에 PARK pinned-lend-blocked, 대여 그룹 리셋권 대기 없음" \
  "$(decide "$LJ OPEN | PIN | RP | CCX(.windows.five_hour.utilization = 0.9) | DL1")" \
  "$(plb five-hour-cap) and (has(\"reserve\") | not)"
expect "대여-고정: resume 이 u 에 묶임(죽은 임대) → PARK resume-bound-ineligible" "$(decide "$LJ OPEN | PIN | RSM(\"a\")")" \
  '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
expect "대여-고정: resume 이 u 의 살아 있는 임대 → PARK resume-bound-ineligible" \
  "$(decide "$LJ OPEN | PIN | LIVE(\"a\"; true) | REQ({event: \"resume\"})")" '.verdict == "PARK" and .reason == "resume-bound-ineligible"'
expect "대여-고정: u 의 살아 있는 임대는 sticky 로 잇지 않는다" "$(decide "$LJ OPEN | PIN | LIVE(\"a\"; true) | REQ({event: \"crash-retry\"})")" \
  '.verdict == "GRANT" and .account == "cc"'
expect "대여-고정: u 의 살아 있는 임대는 첫 요청 멱등으로 잇지 않는다" "$(decide "$LJ OPEN | PIN | LIVE(\"a\"; true) | REQ({nonce: \"n-r1-S1\"})")" \
  '.verdict == "GRANT" and .account == "cc"'
# 한도 뒤 재배정은 고정 계정을 제외하지 않는다. 회수된 스테이지의 죽은 자기 임대가 남아
# 제외 계정이 고정 계정이어도, 고정 행 자신의 입장 판정으로 부여하거나 기다린다.
for ev in limit-reclaim first-reject; do
  pexpect "대여-고정: 죽은 cc 임대가 남은 $ev → GRANT cc" \
    "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; false) | REQ({event: \"$ev\"}) | REQ({after_wait: true})")" \
    '.verdict == "GRANT" and .account == "cc" and .basis == "after-wait"'
  pexpect "대여-고정: 묶인 계정이 cc 인 $ev → GRANT cc" "$(decide "$LJ OPEN | PIN | REQ({event: \"$ev\"}) | REQ({bound_account: \"cc\"})")" \
    '.verdict == "GRANT" and .account == "cc" and .basis == "reassigned-after-limit"'
  o1=$(decide "$LJ OPEN | PIN | CL | LIVE(\"cc\"; false) | REQ({event: \"$ev\"})")
  o2=$(decide "$LJ OPEN | PIN | CL | LIVE(\"cc\"; false)")
  pexpect "대여-고정: 닫힘 + 죽은 cc 임대의 $ev → PARK pinned-lend-blocked(closed)" "$o1" "$(plb closed)"
  pexpect "대여-고정: 닫힘 + 죽은 cc 임대의 첫 요청 → PARK pinned-lend-blocked(closed)" "$o2" "$(plb closed)"
  check "대여-고정: 닫힘 + 죽은 cc 임대의 $ev 는 첫 요청과 같은 판정" \
    "$(printf '%s' "$o1" | jq -c '[.verdict, .reason, .account, .why]')" "$(printf '%s' "$o2" | jq -c '[.verdict, .reason, .account, .why]')"
  pexpect "대여-고정: 소진 창 + 죽은 cc 임대의 $ev → PARK pinned-lend-blocked(ceiling)" \
    "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; false) | CCD(.mode = \"open\") | CCX(.windows.seven_day.utilization = 1.0) | REQ({event: \"$ev\"})")" \
    "$(plb ceiling)"
done
expect "대여-고정 대조: 고정 없는 limit-reclaim 은 제외 계정을 건너뛴다" \
  "$(decide "$LJ OPEN | LIVE(\"a\"; false) | REQ({event: \"limit-reclaim\"})")" '(.verdict == "GRANT" and .account == "a") | not'
for st in absent corrupt; do
  f="OPEN | PIN | .inventory = {state: \"$st\", accounts: []}"
  pexpect "대여-고정: 인벤토리 $st → PARK lent-seat-unrouted, 고정 계정과 인벤토리 무효 안내" "$(decide "$LJ $f")" \
    '.verdict == "PARK" and .reason == "lent-seat-unrouted" and .account == "cc" and .why == null
     and (.recovery | contains("cc")) and (.recovery | contains("인벤토리 무효"))'
done
pexpect "대여-고정: 고정 계정이 인벤토리에 없음 → PARK lent-seat-unrouted, 그 계정과 등록 안내" "$(decide "$LJ OPEN | .seat.lane = \"zz\"")" \
  '.verdict == "PARK" and .reason == "lent-seat-unrouted" and .account == "zz" and .why == null
   and (.recovery | contains("인벤토리에 없다")) and (.recovery | contains("zz"))'
pexpect "대여-고정: 후보 없음 + 교대 → shift-seat-fallback 아닌 PARK pinned-lend-blocked(closed)" "$(decide "$LJ OPEN | PIN | CL | SHIFT")" \
  "$(plb closed)"
expect "대여-고정 대조: 고정 없는 교대의 후보 없음은 좌석" "$(decide "$LJ UBLK | CL | SHIFT")" '.verdict == "GRANT" and .basis == "shift-seat-fallback"'
KS=$(tr_key r1 'shift#1')
OC=".leases.corrupt = [{key: \"$KS\", path: \"/t/$KS.lease\"}]"
expect "대여-고정: 교대의 자기 임대 깨짐 → PARK own-lease-corrupt, 고정 계정을 싣는다" "$(decide "$LJ OPEN | PIN | SHIFT | $OC")" \
  '.verdict == "PARK" and .reason == "own-lease-corrupt" and .account == "cc" and .why == null'
expect "대여-고정 대조: 고정 없는 교대의 자기 임대 깨짐은 좌석" "$(decide "$LJ OPEN | SHIFT | $OC")" '.verdict == "GRANT" and .basis == "shift-seat-fallback"'
d=$(tnew lend-pin-brw)
BP=$(lb_bp lend-pin-brw)
lb_rec "$BP" none a
expect "대여-고정: 교대 거래의 되돌림은 좌석 아님" "$(lbx "$d" "$BP" "$LJ OPEN | PIN | SHIFT" "cp '$LB/intent-b.json' '$BP'")" "$WAITC"

# 고정 요청의 PARK 는 판정 순서상 고정 판정보다 앞에서 나도 고정 계정을 싣는다. 이유와
# 안내는 그대로이고 `why` 는 null 이다. 고정 없는 같은 문맥은 계정 칸을 싣지 않는다.
TC='.leases.state = "corrupt" | .leases.corrupt = [{key: null, path: "/t/x.lease"}]'
for row in "$TC#lease-table-corrupt" '.borrow = {state: "corrupt"}#borrow-record-corrupt'; do
  pexpect "고정-계정: 새 기동의 ${row#*#} → 고정 계정을 싣는다" "$(decide "$LJ OPEN | PIN | ${row%#*}")" \
    ".verdict == \"PARK\" and .reason == \"${row#*#}\" and .account == \"cc\" and .why == null"
  expect "고정-계정 대조: 고정 없는 새 기동의 ${row#*#} → 계정 칸 없음" "$(decide "$LJ OPEN | ${row%#*}")" \
    ".verdict == \"PARK\" and .reason == \"${row#*#}\" and (has(\"account\") | not)"
done
expect "고정-계정: 재개의 lease-table-corrupt → 고정 계정을 싣는다" "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; false) | RSM(\"cc\") | $TC")" \
  '.verdict == "PARK" and .reason == "lease-table-corrupt" and .account == "cc" and .why == null'
expect "고정-계정: 재개의 resume-bound-ineligible → 고정 계정을 싣는다" "$(decide "$LJ OPEN | PIN | CL | LIVE(\"cc\"; false) | RSM(\"cc\")")" \
  '.verdict == "PARK" and .reason == "resume-bound-ineligible" and .account == "cc" and .why == null'
expect "고정-계정 대조: 고정 없는 재개의 resume-bound-ineligible → 계정 칸 없음" "$(decide "$LJ OPEN | CL | LIVE(\"cc\"; false) | RSM(\"cc\")")" \
  '.verdict == "PARK" and .reason == "resume-bound-ineligible" and (has("account") | not)'

# 대여 등록 행에 묶인 재개는 끝 시각을 모를 때만 기다리지 않는다. 5시간 상한을 1000 으로
# 낮추면 열린 cc 의 대여 검사는 통과하고 입장 판정만 cap 으로 떨어진다. 5시간 리셋 시각이
# 없으면 그 판정의 끝 시각도 없다.
NOR5='CCX(.windows.five_hour.resets_at_epoch = null)'
LOWCAP='.config.cap_bp = 1000'
expect "대여-재개: 죽은 cc 임대·입장 판정이 끝 시각 없이 막힘 → PARK pinned-lend-blocked(cap)" \
  "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; false) | RSM(\"cc\") | $LOWCAP | $NOR5")" "$(plb cap) and (has(\"ready_at\") | not)"
expect "대여-재개: 죽은 cc 임대·입장 판정이 끝 시각을 냄 → WAIT resume-bound-no-room" \
  "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; false) | RSM(\"cc\") | $LOWCAP")" \
  '.verdict == "WAIT" and .reason == "resume-bound-no-room" and .account == "cc" and (.until_epoch | type) == "number"'
expect "대여-재개: 살아 있는 cc 임대 + X·끝 시각 모름 → PARK pinned-lend-blocked(exhausted)" \
  "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; true) | REQ({event: \"resume\"}) | CCX(.windows.seven_day.utilization = 1.0 | .windows.seven_day.resets_at_epoch = null)")" \
  "$(plb exhausted)"
expect "대여-재개: 살아 있는 cc 임대 + X·끝 시각 앎 → WAIT resume-bound-exhausted" \
  "$(decide "$LJ OPEN | PIN | LIVE(\"cc\"; true) | REQ({event: \"resume\"}) | CCX(.windows.seven_day.utilization = 1.0)")" \
  '.verdict == "WAIT" and .reason == "resume-bound-exhausted" and .account == "cc" and (.until_epoch | type) == "number"'

# ===========================================================================
# 발행 전용 행 고정. 인벤토리에 발행 전용 행 p(예약 아님, 무인 꺼짐, 대여 꺼짐)를 더하고
# cc 와 같은 조직의 사용량 행을 더한 뒤 seat.lane = "p" 로 고정한다. 같은 관측 시각의 두
# 행 가운데 그룹 창은 큰 쪽이라, p 행의 주간 값이 그룹의 주간 값이다. 발행 전용 행은
# 차용·σ·FIFO 를 보지 않고 주간 9800 bp 아래에서만 새로 입장한다.
# ===========================================================================
PJ="$LJ"'
  def PROW: A("p") + {unattended: "disabled", publish_only: true};
  def PX(f): .usage.accounts |= map(if .id == "p" then f else . end);
  def PINV(f): .inventory.accounts |= map(if .id == "p" then f else . end);
  def PUB0: .inventory.accounts += [PROW] | CCX(. + {org_hash: "hc"}) | .seat.lane = "p";
  def PUB($u7): PUB0 | .usage.accounts += [UA("p"; 0.1; $u7) + {org_hash: "hc"}];
  def OLD7: PX(.windows.seven_day.observed_at_epoch = ($now - 4000)) | CCX(.windows.seven_day.observed_at_epoch = ($now - 4000));
  def OLD5: PX(.windows.five_hour.observed_at_epoch = ($now - 4000)) | CCX(.windows.five_hour.observed_at_epoch = ($now - 4000));'
PG='.verdict == "GRANT" and .account == "p"'
pexpect "발행-고정: 대여 닫힘(cc) + 주간 0.5 → GRANT p" "$(decide "$PJ OPEN | CL | PUB(0.5)")" "$PG and .basis == \"first\""
pexpect "발행-고정: 차용 중 + 주간 0.5 → GRANT p" \
  "$(decide "$PJ OPEN | CL | PUB(0.5) | CCX(.org_hash = \"hd\") | .usage.accounts |= map(if .id == \"a\" then . + {org_hash: \"hd\"} else . end) | LEND(\"a\")")" \
  "$PG"
pexpect "발행-고정: 주간 0.979 → GRANT p" "$(decide "$PJ OPEN | PUB(0.979)")" "$PG"
out=$(decide "$PJ OPEN | PUB(0.98)")
pexpect "발행-고정: 주간 0.98 → PARK pinned-publish-blocked(reserve)" "$out" "$(ppb reserve)"
expect "발행-고정: reserve 안내는 계정·상한·사용률·리셋 시각을 담는다" "$out" \
  "(.recovery | contains(\"발행 전용 계정 p\")) and (.recovery | contains(\"98%\")) and (.recovery | contains(\"(98%)\"))
   and (.recovery | contains(\"($((NOW + 86400)))\")) and (has(\"ready_at\") | not)"
pexpect "발행-고정: 5시간 1.0 → PARK pinned-publish-blocked(exhausted)" "$(decide "$PJ OPEN | PUB(0.5) | PX(.windows.five_hour.utilization = 1.0)")" \
  "$(ppb exhausted)"
pexpect "발행-고정: 주간 관측이 TTL 밖 → PARK pinned-publish-blocked(window-unknown)" "$(decide "$PJ OPEN | PUB(0.5) | OLD7")" \
  "$(ppb window-unknown)"
pexpect "발행-고정: 사용량 파일 낡음 → PARK pinned-publish-blocked(usage-stale)" \
  "$(decide "$PJ OPEN | PUB(0.5) | .usage.written_at_epoch = (\$now - 1000)")" "$(ppb usage-stale)"
out=$(decide "$PJ OPEN | PUB(0.5) | PX(.login = \"expired\")")
pexpect "발행-고정: 로그인 끊김 → PARK pinned-publish-blocked(logged-out)" "$out" "$(ppb logged-out)"
expect "발행-고정: 로그인 끊김 안내는 claude /login 이다" "$out" '.recovery | contains("claude /login")'
pexpect "발행-고정: 디렉터리 불일치 → PARK pinned-publish-blocked(mismatch)" \
  "$(decide "$PJ OPEN | PUB(0.5) | PX(.config_dir = \"/h/.claude-q\")")" "$(ppb mismatch)"
pexpect "발행-고정: 같은 그룹의 큰 예약(σ) + 주간 0.9 → GRANT p, σ 를 보지 않는다" \
  "$(decide "$PJ OPEN | PUB(0.9) | "'ITEMS([LR("r9"; "S9"; "cc"; "grant"; {five_hour: 6000, seven_day: 6000}; true; 1)])')" "$PG"
pexpect "발행-고정: FIFO 대기 항목이 있어도 GRANT p" \
  "$(decide "$PJ OPEN | PUB(0.5) | ITEMS([LR(\"r9\"; \"S9\"; \"p\"; \"wait\"; null; true; 1)])")" "$PG"
for ev in limit-reclaim first-reject; do
  pexpect "발행-고정: 죽은 p 임대가 남은 $ev → GRANT p" \
    "$(decide "$PJ OPEN | PUB(0.5) | LIVE(\"p\"; false) | REQ({event: \"$ev\"})")" "$PG"
  pexpect "발행-고정: 주간 0.98 의 $ev → PARK pinned-publish-blocked(reserve)" \
    "$(decide "$PJ OPEN | PUB(0.98) | LIVE(\"p\"; false) | REQ({event: \"$ev\"})")" "$(ppb reserve)"
done
# 유지. 살아 있는 임대는 예비분 상한을 넘은 뒤에도 끝까지 간다. 소진(X)이면 유지하지 않는다.
expect "발행-유지: 살아 있는 p 임대 + 주간 0.99 의 crash-retry → GRANT sticky" \
  "$(decide "$PJ OPEN | PUB(0.99) | LIVE(\"p\"; true) | REQ({event: \"crash-retry\"})")" "$PG and .basis == \"sticky\""
expect "발행-유지: 살아 있는 p 임대 + 주간 0.99 의 첫 요청 멱등 → GRANT first" \
  "$(decide "$PJ OPEN | PUB(0.99) | LIVE(\"p\"; true) | REQ({nonce: \"n-r1-S1\"})")" "$PG and .basis == \"first\""
expect "발행-유지: 살아 있는 p 임대 + 주간 1.0 의 crash-retry → PARK pinned-publish-blocked(exhausted)" \
  "$(decide "$PJ OPEN | PUB(1.0) | LIVE(\"p\"; true) | REQ({event: \"crash-retry\"})")" "$(ppb exhausted)"
pexpect "발행-유지: 살아 있는 p 임대 + 주간 1.0 의 첫 요청 멱등 → PARK pinned-publish-blocked(exhausted)" \
  "$(decide "$PJ OPEN | PUB(1.0) | LIVE(\"p\"; true) | REQ({nonce: \"n-r1-S1\"})")" "$(ppb exhausted)"
# 재개.
expect "발행-재개: p 에 묶임(죽은 임대) + 주간 0.5 → GRANT resume-bound" \
  "$(decide "$PJ OPEN | PUB(0.5) | LIVE(\"p\"; false) | RSM(\"p\")")" "$PG and .basis == \"resume-bound\" and .txn.op == \"write\""
expect "발행-재개: p 에 묶임(죽은 임대) + 주간 0.99 → PARK pinned-publish-blocked(reserve)" \
  "$(decide "$PJ OPEN | PUB(0.99) | LIVE(\"p\"; false) | RSM(\"p\")")" "$(ppb reserve)"
expect "발행-재개: 살아 있는 p 임대 + X → 대기 아닌 PARK pinned-publish-blocked(exhausted)" \
  "$(decide "$PJ OPEN | PUB(1.0) | LIVE(\"p\"; true) | REQ({event: \"resume\"})")" "$(ppb exhausted)"
expect "발행-재개: p 에 묶임 + 로그인 끊김 → PARK resume-logged-out, 고정 계정" \
  "$(decide "$PJ OPEN | PUB(0.5) | LIVE(\"p\"; false) | RSM(\"p\") | PX(.login = \"expired\")")" \
  '.verdict == "PARK" and .reason == "resume-logged-out" and .account == "p"'
expect "발행-재개: p 에 묶임 + 디렉터리 불일치 → PARK pinned-publish-blocked(mismatch)" \
  "$(decide "$PJ OPEN | PUB(0.5) | LIVE(\"p\"; false) | RSM(\"p\") | PX(.config_dir = \"/h/.claude-q\")")" "$(ppb mismatch)"
expect "발행-재개: p 에 묶임 + 임대 표 깨짐 → PARK lease-table-corrupt, 고정 계정" \
  "$(decide "$PJ OPEN | PUB(0.5) | LIVE(\"p\"; false) | RSM(\"p\") | $TC")" \
  '.verdict == "PARK" and .reason == "lease-table-corrupt" and .account == "p" and .why == null'
expect "발행-재개: p 에 묶임 + 차용 기록 깨짐 → PARK borrow-record-corrupt, 고정 계정" \
  "$(decide "$PJ OPEN | PUB(0.5) | LIVE(\"p\"; false) | RSM(\"p\") | .borrow = {state: \"corrupt\"}")" \
  '.verdict == "PARK" and .reason == "borrow-record-corrupt" and .account == "p" and .why == null'
expect "발행-재개: 고정 없는 요청이 p 에 묶임 + 주간 0.5 → GRANT resume-bound" \
  "$(decide "$PJ OPEN | PUB(0.5) | del(.seat.lane) | LIVE(\"p\"; false) | RSM(\"p\")")" "$PG and .basis == \"resume-bound\""
# 행 종류.
expect "발행-고정 대조: 고정 없는 요청은 u 가 모두 막혀도 p 를 고르지 않는다" \
  "$(decide "$PJ UBLK | CL | PUB(0.5) | del(.seat.lane)")" '(.verdict == "GRANT" and .account == "p") | not'
pexpect "발행-고정: seat.lane 이 u 계정 → PARK pinned-lane-ineligible" "$(decide "$PJ OPEN | PUB(0.5) | .seat.lane = \"a\"")" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "a" and .why == null and (.recovery | contains("a"))'
pexpect "발행-고정: publish_only 가 \"yes\" → PARK pinned-lane-ineligible" "$(decide "$PJ OPEN | PUB(0.5) | PINV(.publish_only = \"yes\")")" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "p"'
pexpect "발행-고정: 발행 전용이면서 예약·대여 auto → PARK pinned-lane-ineligible" \
  "$(decide "$PJ OPEN | PUB(0.5) | "'PINV(. + {interactive_reserved: true, interactive_lending: "auto"})')" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "p"'
# 사용량 행 없음. 신원 대조를 할 수 없으면 새로 입장하지도 유지하지도 않는다.
pexpect "발행-고정: 사용량 행 없음 → PARK pinned-publish-blocked(usage-row-missing)" "$(decide "$PJ OPEN | PUB0")" "$(ppb usage-row-missing)"
pexpect "발행-유지: 사용량 행 없음 + 살아 있는 p 임대의 첫 요청 멱등 → 유지하지 않는다" \
  "$(decide "$PJ OPEN | PUB0 | LIVE(\"p\"; true) | REQ({nonce: \"n-r1-S1\"})")" "$(ppb usage-row-missing)"
expect "발행-재개: 사용량 행 없음 + p 에 묶임 → PARK pinned-publish-blocked(usage-row-missing)" \
  "$(decide "$PJ OPEN | PUB0 | LIVE(\"p\"; false) | RSM(\"p\")")" "$(ppb usage-row-missing)"
# 쓰기 거래. 재검증은 발행 전용 행의 새 기록에 일반 창 검사를 쓰지 않는다.
d=$(tnew pub-sigma)
BP=$(lb_bp pub-sigma)
lb_rec "$BP" none a
put_lease "$d" r9 S9 grant cc '{"five_hour":6000,"seven_day":6000}' "$TR_HOLDER" "$TR_HOLDER_FP" 1 n-r9-S9
out=$(lbx "$d" "$BP" "$PJ OPEN | PUB(0.97)" ":")
pexpect "발행-거래: 주간 0.97 과 큰 σ 의 새 쓰기 → 재검증을 지나 GRANT p" "$out" "$PG"
check "발행-거래: 큰 σ 의 새 쓰기 뒤 임대 둘" "$(count_files "$d")" 2
d=$(tnew pub-brw)
BP=$(lb_bp pub-brw)
lb_rec "$BP" borrowed a
out=$(lbx "$d" "$BP" "$PJ OPEN | PUB(0.5) | LEND(\"a\")" ":")
pexpect "발행-거래: 차용 중의 새 쓰기는 되돌리지 않는다" "$out" "$PG"
check "발행-거래: 차용 중의 새 쓰기 뒤 임대 하나" "$(count_files "$d")" 1
i=0
for f in 'REQ({nonce: "n-r1-S1"})|같은 nonce' '.|nonce 없는 멱등'; do
  i=$((i + 1))
  d=$(tnew "pub-u-hold-$i")
  live_lease "$d" r1 S1 p
  BP=$(lb_bp "pub-u-hold-$i")
  lb_rec "$BP" none a
  out=$(lbx "$d" "$BP" "$PJ OPEN | PUB(0.5) | OLD5 | ${f%%|*}" ":")
  expect "발행-거래: 창 하나 미상 + 살아 있는 p 임대의 ${f#*|} 유지 → GRANT, lease-contention 아님" "$out" "$PG and .nonce == \"n-r1-S1\""
  check "발행-거래: 창 하나 미상의 ${f#*|} 유지 뒤 임대 유지" "$(count_files "$d")" 1
done

# ===========================================================================
# 고정 계정의 이관. 이관 가능(`request.migratable`)을 싣고 고정에 출처(`seat.pin_source`)가
# 있는 요청만 이관 판정에 든다. `MIG` 는 발행 행 p 의 사람 고정, `RREC` 는 무인 계정 a 에
# 런 기록으로 이어진 이관 고정이다. 발행 행이 주간 예비분 상한(9800)에 닿았거나 주간 창
# 때문에 소진됐으면, 정책을 통과하고 사용량이 신선하며 주간 창을 알고 그 사용량이 상한
# 아래인 다른 무인 계정 가운데 입장을 통과한 쪽으로 옮긴다. 이관 고정은 주간 창 술어에서만
# 다시 옮기고, 그 밖에는 고정 계정 하나를 보통 무인 계정의 입장 규칙으로 판정한다. 이 절의
# 사례는 고정 입장 판정 집계에 넣지 않는다 — 이관 고정은 방 수로 기다릴 수 있다.
# ===========================================================================
MJ="$PJ"'
  def MIG: REQ({migratable: true}) | .seat.pin_source = "host";
  def RREC: REQ({migratable: true}) | .seat.lane = "a" | .seat.pin_source = "run-record";
  def AX(f): .usage.accounts |= map(if .id == "a" then f else . end);
  def AINV(f): .inventory.accounts |= map(if .id == "a" then f else . end);
  def MB($u5; $u7): .inventory.accounts += [A("b")] | .usage.accounts += [UA("b"; $u5; $u7)];
  def ORGH($ids): .usage.accounts |= map(if (.id as $i | $ids | index($i)) != null then . + {org_hash: "h"} else . end);
  def LENDAT($id; $lane): .borrow = (BRW("borrowed"; $id; ("/h/.claude-" + $id)) | .lane_config_dir = $lane);
  def CCLEND($id): LENDAT($id; "/h/.claude-cc");
  def DRES: .inventory.accounts += [A("d") + {interactive_reserved: true, unattended: "disabled"}] | .usage.accounts += [UA("d"; 0.1; 0.1)];'
mg() { printf '.verdict == "GRANT" and .account == "%s" and .migrated == {from: "%s", to: "%s", why: "%s"}' "$2" "$1" "$2" "$3"; }
NOFRESH='(has("fresh") | not)'
NOMIG='(has("migrated") | not)'
# 이 절의 판정은 사건·구속 계정과 함께 한 줄씩 모은다. 절 끝의 단언이 모은 WAIT 가 모두
# 대기 행 작성기에 기록될 수 있는 봉투인지 본다.
MIGSEEN="$WORK/migseen"
: > "$MIGSEEN"
mdecide() {
  local c e
  c=$(ctx "$1")
  e=$(printf '%s' "$c" | bash "$TR_ROUTE" decide)
  printf '%s' "$c" | jq -c --argjson e "$e" '{event: .request.event, bound: (.request.bound_account // null), env: $e}' >> "$MIGSEEN"
  printf '%s' "$e"
}
# 이관이 드는 다섯 사건. 재개만 새 세션이다.
expect "이관: 발행 행 reserve 의 첫 요청 → GRANT a, 이관 칸" "$(mdecide "$MJ OPEN | PUB(0.98) | MIG")" \
  "$(mg p a reserve) and .basis == \"first\" and $NOFRESH and .txn.op == \"write\""
for ev in limit-reclaim first-reject crash-retry hollow-retry; do
  expect "이관: 발행 행 reserve·죽은 p 임대의 $ev → GRANT a, fresh 없음" \
    "$(mdecide "$MJ OPEN | PUB(0.98) | LIVE(\"p\"; false) | REQ({event: \"$ev\"}) | MIG")" "$(mg p a reserve) and $NOFRESH"
  expect "이관 대조: 이관 가능 없는 $ev 는 지금 그대로 PARK reserve" \
    "$(mdecide "$MJ OPEN | PUB(0.98) | LIVE(\"p\"; false) | REQ({event: \"$ev\"}) | .seat.pin_source = \"host\"")" "$(ppb reserve)"
done
expect "이관: 발행 행 reserve·죽은 p 임대의 resume → GRANT a, fresh, resume-bound" \
  "$(mdecide "$MJ OPEN | PUB(0.98) | LIVE(\"p\"; false) | RSM(\"p\") | MIG")" \
  "$(mg p a reserve) and .fresh == true and .basis == \"resume-bound\""
# 첫 줄(새 기동) × 원인.
expect "이관 표 첫 줄: 주간 소진 → GRANT a, 원인 exhausted" "$(mdecide "$MJ OPEN | PUB(1.0) | MIG")" "$(mg p a exhausted) and $NOFRESH"
expect "이관 표 첫 줄: 5시간 소진 + 주간 0.99 → GRANT a, 원인 exhausted" \
  "$(mdecide "$MJ OPEN | PUB(0.99) | PX(.windows.five_hour.utilization = 1.0) | MIG")" "$(mg p a exhausted)"
out=$(mdecide "$MJ OPEN | PUB(0.5) | PX(.windows.five_hour.utilization = 1.0) | MIG")
expect "이관 표 첫 줄: 5시간만 소진 → 이관 아닌 WAIT group-exhausted, 5시간 리셋 시각" "$out" \
  ".verdict == \"WAIT\" and .reason == \"group-exhausted\" and .until_epoch == $((NOW + 3600))"
expect "이관 대조: 5시간만 소진·이관 가능 없음 → PARK exhausted" \
  "$(mdecide "$MJ OPEN | PUB(0.5) | PX(.windows.five_hour.utilization = 1.0)")" "$(ppb exhausted)"
for row in 'logged-out|PX(.login = "expired")' 'mismatch|PX(.config_dir = "/h/.claude-q")' \
           'usage-stale|.usage.written_at_epoch = ($now - 1000)' 'window-unknown|OLD7'; do
  expect "이관 표 첫 줄: 발행 행 ${row%%|*} → 지금 그대로 PARK" "$(mdecide "$MJ OPEN | PUB(0.98) | ${row#*|} | MIG")" "$(ppb "${row%%|*}")"
done
expect "이관 표 첫 줄: 발행 행 사용량 행 없음 → 지금 그대로 PARK" "$(mdecide "$MJ OPEN | PUB0 | MIG")" "$(ppb usage-row-missing)"
expect "이관 표 첫 줄: 주간 0.5 → 이관 없이 GRANT p" "$(mdecide "$MJ OPEN | PUB(0.5) | MIG")" "$PG and $NOMIG"
# 이관 고정의 첫 줄.
expect "이관 고정: 상한 아래·입장 통과 → GRANT a, 이관 칸 없음" "$(mdecide "$MJ OPEN | RREC")" \
  '.verdict == "GRANT" and .account == "a" and .basis == "first" and (has("migrated") | not) and (has("fresh") | not)'
out=$(mdecide "$MJ UBLK | RREC")
expect "이관 고정: 5시간 막힘 → pinned-lend-blocked 아닌 WAIT no-room, 계정 a 의 그룹" "$out" \
  '.verdict == "WAIT" and .reason == "no-room" and (.until_epoch | type) == "number"'
expect "이관 고정: 종류 없는 옛 FIFO 대기 항목 → WAIT fifo-yield" "$(mdecide "$MJ OPEN | RREC | ITEMS([LR(\"r9\"; \"S9\"; \"a\"; \"wait\"; null; true; 1)])")" \
  '.verdict == "WAIT" and .reason == "fifo-yield"'
expect "이관 고정: 로그인 끊김 → PARK resume-logged-out" "$(mdecide "$MJ OPEN | RREC | AX(.login = \"expired\")")" \
  '.verdict == "PARK" and .reason == "resume-logged-out" and .account == "a"'
expect "이관 고정: 디렉터리 불일치 → PARK pinned-lane-ineligible(mismatch)" "$(mdecide "$MJ OPEN | RREC | AX(.config_dir = \"/h/.claude-q\")")" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "a" and .why == "mismatch" and (.recovery | contains("a"))'
expect "이관 고정: 무인 켜짐 아님 → PARK pinned-lane-ineligible(unattended-off)" "$(mdecide "$MJ OPEN | RREC | AINV(.unattended = \"disabled\")")" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "a" and .why == "unattended-off"'
expect "이관 고정: 그룹 예약 → PARK pinned-lane-ineligible(group-reserved)" \
  "$(mdecide "$MJ OPEN | RREC | AX(. + {org_hash: \"h\"}) | CCX(. + {org_hash: \"h\"})")" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "a" and .why == "group-reserved"'
expect "이관 고정: 차용 중만 → 기증자 a 를 실은 WAIT pinned-borrowed, 계정 a 의 그룹" "$(mdecide "$MJ OPEN | RREC | LEND(\"a\")")" \
  '.verdict == "WAIT" and .reason == "pinned-borrowed" and .account == "a" and .group == "acct:a" and .until_epoch == null and .cost == null'
# cc 레인이 고정 계정 a 의 org 를 차용해 a 의 묶음이 cc 행 때문에만 예약된 경우. 레인 행은
# 차용 기록의 레인 디렉터리와 같은 행이고, 맞는 행이 없으면 id cc 다.
for lane in 'CCLEND("a")|레인 디렉터리가 cc 행' 'LEND("a")|레인 디렉터리가 어느 행과도 다름'; do
  expect "이관 고정: 차용 예약(${lane#*|}) → PARK 아닌 WAIT pinned-borrowed, 기증자 a" \
    "$(mdecide "$MJ OPEN | RREC | ORGH([\"a\", \"cc\"]) | ${lane%%|*}")" \
    '.verdict == "WAIT" and .reason == "pinned-borrowed" and .account == "a" and .group == "org:h" and .until_epoch == null and .cost == null and .txn.op == "none"'
done
expect "이관 고정: 같은 org 의 b 가 기증자인 차용 예약 → WAIT pinned-borrowed, 기증자 b" \
  "$(mdecide "$MJ OPEN | RREC | MB(0.1; 0.2) | ORGH([\"a\", \"b\", \"cc\"]) | CCLEND(\"b\")")" \
  '.verdict == "WAIT" and .reason == "pinned-borrowed" and .account == "b" and .group == "org:h"'
expect "이관 고정: 차용 중이어도 같은 org 에 레인 아닌 예약 행이 있으면 PARK group-reserved" \
  "$(mdecide "$MJ OPEN | RREC | DRES | ORGH([\"a\", \"cc\", \"d\"]) | CCLEND(\"a\")")" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "a" and .why == "group-reserved"'
expect "이관 고정: 레인 디렉터리가 b 행과 맞아 예약을 만드는 cc 가 레인이 아니면 PARK group-reserved" \
  "$(mdecide "$MJ OPEN | RREC | MB(0.1; 0.2) | ORGH([\"a\", \"cc\"]) | LENDAT(\"a\"; \"/h/.claude-b\")")" \
  '.verdict == "PARK" and .reason == "pinned-lane-ineligible" and .account == "a" and .why == "group-reserved"'
# 분류 보기의 차용 예약 표지. 차용 예약 묶음의 차용 표지 보기에만 붙고, 차용 없는 그룹
# 예약과 예약 없는 차용에는 없다.
check "이관 분류: 차용 예약 묶음의 a 는 reserved_by_borrow 와 group_reserved 를 함께 싣는다" \
  "$(classify "$MJ OPEN | RREC | ORGH([\"a\", \"cc\"]) | CCLEND(\"a\")" | jq -c '[.accounts[] | select(.id == "a") | [.group_reserved, .reserved_by_borrow]]')" '[[true,true]]'
check "이관 분류: 차용 없는 그룹 예약에는 reserved_by_borrow 가 없다" \
  "$(classify "$MJ OPEN | RREC | ORGH([\"a\", \"cc\"])" \
     | jq -c '[.accounts | length > 0, ([.[] | select(has("reserved_by_borrow"))] | length), ([.[] | select(.id == "a") | .group_reserved])]')" '[true,0,[true]]'
check "이관 분류: 예약 없는 차용에는 reserved_by_borrow 가 없다" \
  "$(classify "$MJ OPEN | RREC | LEND(\"a\")" \
     | jq -c '[.accounts | length > 0, ([.[] | select(has("reserved_by_borrow"))] | length), ([.[] | select(.id == "a") | .borrowed])]')" '[true,0,["donor"]]'
check "이관 분류: 레인 아닌 예약 행이 있는 차용에는 reserved_by_borrow 가 없다" \
  "$(classify "$MJ OPEN | RREC | DRES | ORGH([\"a\", \"cc\", \"d\"]) | CCLEND(\"a\")" \
     | jq -c '[.accounts[] | select(.id == "a") | [.group_reserved, has("reserved_by_borrow")]]')" '[[true,false]]'
expect "이관 고정: 주간 0.99 → b 로 다시 이관, 원인 cap" "$(mdecide "$MJ OPEN | RREC | AX(.windows.seven_day.utilization = 0.99) | MB(0.1; 0.2)")" \
  "$(mg a b cap) and $NOFRESH"
expect "이관 고정: 주간 소진 → b 로 다시 이관, 원인 exhausted" "$(mdecide "$MJ OPEN | RREC | AX(.windows.seven_day.utilization = 1.0) | MB(0.1; 0.2)")" \
  "$(mg a b exhausted)"
expect "이관 고정: 주간 0.99·다른 후보 없음 → 현재 고정 계정은 후보 아님, PARK no-successor" \
  "$(mdecide "$MJ OPEN | RREC | AX(.windows.seven_day.utilization = 0.99)")" \
  '.verdict == "PARK" and .reason == "pinned-publish-no-successor" and .account == "a" and .why == "cap"'
expect "이관 고정 대조: 이관 가능 없는 run-record 고정 → 지금 그대로 PARK pinned-lane-ineligible" \
  "$(mdecide "$MJ OPEN | .seat.lane = \"a\" | .seat.pin_source = \"run-record\"")" '.verdict == "PARK" and .reason == "pinned-lane-ineligible"'
expect "이관 고정 대조: 출처 없는 이관 가능 고정 → 지금 그대로 PARK pinned-lane-ineligible" \
  "$(mdecide "$MJ OPEN | .seat.lane = \"a\" | REQ({migratable: true})")" '.verdict == "PARK" and .reason == "pinned-lane-ineligible"'
# 둘째 줄(살아 있는 임대의 재개).
expect "이관 표 둘째 줄: 살아 있는 p 임대 + reserve → 이관 없이 GRANT p resume-bound" \
  "$(mdecide "$MJ OPEN | PUB(0.99) | LIVE(\"p\"; true) | REQ({event: \"resume\"}) | MIG")" "$PG and .basis == \"resume-bound\" and $NOMIG"
expect "이관 표 둘째 줄: 살아 있는 p 임대 + 주간 소진 → 지금 그대로 PARK exhausted" \
  "$(mdecide "$MJ OPEN | PUB(1.0) | LIVE(\"p\"; true) | REQ({event: \"resume\"}) | MIG")" "$(ppb exhausted)"
expect "이관 표 둘째 줄: 이관 고정의 살아 있는 a 임대 + 주간 소진 → WAIT resume-bound-exhausted" \
  "$(mdecide "$MJ OPEN | RREC | LIVE(\"a\"; true) | RSM(\"a\") | AX(.windows.seven_day.utilization = 1.0) | MB(0.1; 0.2)")" \
  '.verdict == "WAIT" and .reason == "resume-bound-exhausted" and .account == "a"'
# 고정 없는 재개의 소진 이관은 고정 갈래에 들지 않는다 — 이관 고정(위), 발행 전용 행에 묶인
# 재개, 대여 등록 행에 묶인 재개는 b 가 받을 수 있어도 지금의 결과다.
expect "소진 이관 대조: 발행 전용 행에 묶인 고정 없는 재개는 옮기지 않는다" \
  "$(decide "$MJ OPEN | PUB(1.0) | del(.seat.lane) | MB(0.1; 0.2) | RSM(\"p\")")" '(has("migrated") | not) and .basis != "resume-migrated"'
for lv in true false; do
  expect "소진 이관 대조: 대여 등록 행(live=$lv)에 묶인 재개는 옮기지 않는다" \
    "$(decide "$MJ OPEN | CCX(.windows.seven_day.utilization = 1.1) | MB(0.1; 0.2) | LIVE(\"cc\"; $lv) | RSM(\"cc\")")" \
    '(has("migrated") | not) and .basis != "resume-migrated"'
done
expect "이관 표 둘째 줄: 이관 고정의 살아 있는 a 임대 + 5시간 막힘 → GRANT a 유지" \
  "$(mdecide "$MJ UBLK | RREC | LIVE(\"a\"; true) | REQ({event: \"resume\"})")" \
  '.verdict == "GRANT" and .account == "a" and .basis == "resume-bound" and (has("fresh") | not)'
expect "이관 표 둘째 줄: 이관 고정의 살아 있는 a 임대 + 로그인 끊김 → PARK resume-logged-out" \
  "$(mdecide "$MJ OPEN | RREC | LIVE(\"a\"; true) | REQ({event: \"resume\"}) | AX(.login = \"expired\")")" \
  '.verdict == "PARK" and .reason == "resume-logged-out"'
# 셋째 줄(살아 있는 임대의 첫 요청 멱등과 crash-retry/hollow-retry).
for f in 'REQ({event: "crash-retry"})|sticky' 'REQ({event: "hollow-retry"})|sticky' 'REQ({nonce: "n-r1-S1"})|first'; do
  expect "이관 표 셋째 줄: 살아 있는 p 임대 + reserve 의 ${f%|*} → GRANT p 유지" \
    "$(mdecide "$MJ OPEN | PUB(0.99) | LIVE(\"p\"; true) | ${f%|*} | MIG")" "$PG and .basis == \"${f#*|}\" and $NOMIG"
  expect "이관 표 셋째 줄: 살아 있는 p 임대 + 주간 소진의 ${f%|*} → GRANT a 이관" \
    "$(mdecide "$MJ OPEN | PUB(1.0) | LIVE(\"p\"; true) | ${f%|*} | MIG")" "$(mg p a exhausted) and $NOFRESH"
  expect "이관 표 셋째 줄: 살아 있는 p 임대 + 5시간만 소진의 ${f%|*} → 첫 줄의 WAIT" \
    "$(mdecide "$MJ OPEN | PUB(0.5) | PX(.windows.five_hour.utilization = 1.0) | LIVE(\"p\"; true) | ${f%|*} | MIG")" \
    '.verdict == "WAIT" and .reason == "group-exhausted"'
  expect "이관 표 셋째 줄: 이관 고정의 살아 있는 a 임대 + 5시간 막힘의 ${f%|*} → GRANT a 유지" \
    "$(mdecide "$MJ UBLK | RREC | LIVE(\"a\"; true) | ${f%|*}")" ".verdict == \"GRANT\" and .account == \"a\" and .basis == \"${f#*|}\""
  check "이관 표 셋째 줄: 이관 고정의 로그인 끊김 ${f%|*} 은 첫 줄과 같은 판정" \
    "$(mdecide "$MJ OPEN | RREC | LIVE(\"a\"; true) | ${f%|*} | AX(.login = \"expired\")" | jq -c '[.verdict, .reason]')" \
    "$(mdecide "$MJ OPEN | RREC | AX(.login = \"expired\")" | jq -c '[.verdict, .reason]')"
done
# 후보와 순서.
expect "이관 후보: 주간 사용량이 작은 b 가 먼저" "$(mdecide "$MJ OPEN | PUB(0.98) | MIG | MB(0.1; 0.05)")" "$(mg p b reserve)"
expect "이관 후보: 주간 사용량이 큰 b 는 뒤" "$(mdecide "$MJ OPEN | PUB(0.98) | MIG | MB(0.1; 0.5)")" "$(mg p a reserve)"
expect "이관 후보: 5시간이 막힌 a 는 건너뛰고 b" "$(mdecide "$MJ UBLK | PUB(0.98) | MIG | MB(0.1; 0.5)")" "$(mg p b reserve)"
out=$(mdecide "$MJ OPEN | PUB(0.98) | MIG | AINV(.unattended = \"disabled\")")
expect "이관 후보 없음: a 무인 꺼짐 → PARK pinned-publish-no-successor, 원 계정과 원인" "$out" \
  '.verdict == "PARK" and .reason == "pinned-publish-no-successor" and .account == "p" and .why == "reserve"'
expect "이관 후보 없음: 안내는 원 계정, 주간 리셋 시각, 계정별 원인을 담는다" "$out" \
  "(.recovery | contains(\"고정 계정 p\")) and (.recovery | contains(\"($((NOW + 86400)))\"))
   and (.recovery | contains(\"a(unattended-off)\")) and (.recovery | contains(\"cc(unattended-off)\"))"
for row in 'window-unknown|AX(.windows.seven_day.observed_at_epoch = ($now - 4000))' 'seven-day-cap|AX(.windows.seven_day.utilization = 0.98)' \
           'logged-out|AX(.login = "expired")' 'mismatch|AX(.config_dir = "/h/.claude-q")' \
           'group-reserved|AX(. + {org_hash: "hc"})'; do
  out=$(mdecide "$MJ OPEN | PUB(0.98) | MIG | ${row#*|}")
  expect "이관 후보 없음: a 의 ${row%%|*} → PARK pinned-publish-no-successor" "$out" \
    ".verdict == \"PARK\" and .reason == \"pinned-publish-no-successor\" and (.recovery | contains(\"a(${row%%|*})\"))"
done
# 차용 때문에만 예약된 묶음의 a 는 group-reserved 가 아니라 차용 쪽 사유로 적힌다.
out=$(mdecide "$MJ OPEN | PUB(0.98) | MIG | AX(. + {org_hash: \"hc\"}) | CCLEND(\"a\")")
expect "이관 후보 없음: 차용 예약 묶음의 a → 복구 줄에 a(borrowed)" "$out" \
  '.verdict == "PARK" and .reason == "pinned-publish-no-successor" and (.recovery | contains("a(borrowed)")) and (.recovery | contains("a(group-reserved)") | not)'
expect "이관 후보: 종류 없는 옛 FIFO 대기 항목으로만 떨어지면 WAIT fifo-yield" \
  "$(mdecide "$MJ OPEN | PUB(0.98) | MIG | ITEMS([LR(\"r9\"; \"S9\"; \"a\"; \"wait\"; null; true; 1)])")" '.verdict == "WAIT" and .reason == "fifo-yield"'
expect "이관 후보: 5시간으로만 떨어지면 WAIT no-room" "$(mdecide "$MJ UBLK | PUB(0.98) | MIG")" '.verdict == "WAIT" and .reason == "no-room"'
# 이관 고정의 재개가 다른 계정에 묶임.
for lv in false true; do
  expect "이관 고정 재개: 묶인 b 임대(live=$lv) → resume-bound-ineligible 아닌 GRANT a, fresh" \
    "$(mdecide "$MJ OPEN | RREC | MB(0.1; 0.2) | LIVE(\"b\"; $lv) | RSM(\"b\")")" \
    '.verdict == "GRANT" and .account == "a" and .fresh == true and .basis == "resume-bound" and (has("migrated") | not)'
done
expect "이관 고정 재개: 묶인 계정이 a → fresh 없음" "$(mdecide "$MJ OPEN | RREC | LIVE(\"a\"; false) | RSM(\"a\")")" \
  '.verdict == "GRANT" and .account == "a" and .basis == "resume-bound" and (has("fresh") | not)'
expect "이관 고정 재개: 주간 0.99·묶인 b → b 로 이관, fresh" \
  "$(mdecide "$MJ OPEN | RREC | AX(.windows.seven_day.utilization = 0.99) | MB(0.1; 0.2) | LIVE(\"b\"; false) | RSM(\"b\")")" \
  "$(mg a b cap) and .fresh == true and .basis == \"resume-bound\""
# 이관 고정의 비-live 재개는 새 기동과 같은 정책 검사·입장 규칙·FIFO 를 받는다. 묶인 계정이
# 고정 계정 a 이든 다른 계정 b 이든 같고, 대기는 차용 대기만 기증자를 싣고 그 밖에는 계정
# 없는 풀 사유다.
for bd in a b; do
  expect "이관 고정 재개(묶인 $bd): 차용 중만 → 기증자 a 를 실은 WAIT pinned-borrowed" \
    "$(mdecide "$MJ OPEN | RREC | MB(0.1; 0.2) | RSM(\"$bd\") | LEND(\"a\")")" \
    '.verdict == "WAIT" and .reason == "pinned-borrowed" and .account == "a" and .group == "acct:a"'
  expect "이관 고정 재개(묶인 $bd): 5시간 막힘 → 계정 없는 WAIT no-room, 리셋 시각" \
    "$(mdecide "$MJ UBLK | RREC | MB(0.1; 0.2) | RSM(\"$bd\")")" \
    '.verdict == "WAIT" and .reason == "no-room" and .account == null and (.until_epoch | type) == "number"'
  expect "이관 고정 재개(묶인 $bd): 종류 없는 옛 FIFO 대기 항목 → WAIT fifo-yield" \
    "$(mdecide "$MJ OPEN | RREC | MB(0.1; 0.2) | RSM(\"$bd\") | ITEMS([LR(\"r9\"; \"S9\"; \"a\"; \"wait\"; null; true; 1)])")" \
    '.verdict == "WAIT" and .reason == "fifo-yield" and .account == null'
  expect "이관 고정 재개(묶인 $bd): 로그인 끊김 → PARK resume-logged-out" \
    "$(mdecide "$MJ OPEN | RREC | MB(0.1; 0.2) | RSM(\"$bd\") | AX(.login = \"expired\")")" \
    '.verdict == "PARK" and .reason == "resume-logged-out"'
  for row in 'mismatch|AX(.config_dir = "/h/.claude-q")' 'unattended-off|AINV(.unattended = "disabled")' \
             'group-reserved|AX(. + {org_hash: "h"}) | CCX(. + {org_hash: "h"})'; do
    expect "이관 고정 재개(묶인 $bd): ${row%%|*} → PARK pinned-lane-ineligible, 계정과 원인" \
      "$(mdecide "$MJ OPEN | RREC | MB(0.1; 0.2) | RSM(\"$bd\") | ${row#*|}")" \
      ".verdict == \"PARK\" and .reason == \"pinned-lane-ineligible\" and .account == \"a\" and .why == \"${row%%|*}\""
  done
done
expect "이관 고정 재개 대조: 이관 가능 없는 고정의 다른 계정 묶임 → 지금 그대로 PARK" \
  "$(mdecide "$MJ OPEN | .seat.lane = \"a\" | .seat.pin_source = \"run-record\" | MB(0.1; 0.2) | LIVE(\"b\"; false) | RSM(\"b\")")" \
  '.verdict == "PARK"'
# 대기 행 작성기의 계약. `resume-bound-*` 사유는 사건이 재개이고 봉투의 계정이 요청의 구속
# 계정과 같을 때만 기록되고(게이트의 재개 구속 검사), 계정은 그 사유와 차용 대기
# `pinned-borrowed` 에만 실린다(원장의 짝 규칙). `pinned-borrowed` 는 게이트의 구속 검사를
# 받지 않아 새 기동에서도 기록된다. 어긋난 WAIT 는 실제 런에서 stage-wait 행이 거부되어
# PARK 로 바뀐다.
check "이관 절: 모은 WAIT 가 모두 대기 행 작성기의 구속 규칙을 지킨다" \
  "$(jq -c 'select(.env.verdict == "WAIT")
            | (.env.reason // "") as $r
            | select((($r | startswith("resume-bound-")) or $r == "pinned-borrowed") != (.env.account != null)
                     or (($r | startswith("resume-bound-"))
                         and (.event != "resume" or .bound == null or .env.account != .bound)))' "$MIGSEEN" | grep -c . || true)" 0
check "이관 절: 모은 WAIT 는 열아홉 줄" "$(jq -c 'select(.env.verdict == "WAIT")' "$MIGSEEN" | grep -c . || true)" 19

# 완료 기준. 고정 요청의 새 기동 입장 판정은 대기로 끝나지 않는다 — 특히 계정 없는
# no-room 대기가 하나도 없다. 모은 줄 수가 어긋나면 사례가 빠졌거나 수집이 끊긴 것이다.
check "고정 입장 판정: 모은 봉투 가운데 WAIT 없음" "$(jq -c 'select(.verdict == "WAIT")' "$PINSEEN" | grep -c . || true)" 0
check "고정 입장 판정: 계정 없는 no-room 없음" \
  "$(jq -c 'select(.reason == "no-room" and .account == null)' "$PINSEEN" | grep -c . || true)" 0
check "고정 입장 판정: 모은 봉투는 쉰 줄" "$(grep -c . "$PINSEEN")" 50

# ===========================================================================
# 새 단계 정렬의 분산과 유지. 두 단계 모두 대여 층·U 부류 다음 키가 W7 과 리셋 손실,
# 그다음 유지(유효한 직전 계정이고 그 그룹의 load5 가 문턱 아래면 0), 분산(load5 = 5시간
# 사용 + 그 그룹 live 임대의 5시간 예약 합), 주간 키다. 유지 문턱은 상한 8000 의 50% 인 4000 이다.
# 직전 계정은 런 디렉터리의 `route-affinity` 를 문맥 `affinity` 로 실은 것이다.
# ===========================================================================
AF_JQ='
def AFON: .config.affinity = {ttl_s: 3600, hold_pct: 50};
def AFF($acct; $age): .affinity = {schema: "cc-cmds-route-affinity v1", run_id: "r1", account: $acct, at_epoch: ($now - $age)};
def U5($id; $u): .usage.accounts |= map(if .id == $id then .windows.five_hour.utilization = $u else . end);
'
# 쏠림 재현. 서로 다른 그룹의 셋, W7 은 모두 0(주간 리셋이 하루 뒤)이다. x 는 주간
# 사용이 0 이라 r7·남은 양이 가장 크고, y·z 는 5000 이다. 직전 부여의 예약을 같은 런의
# live 임대로 쌓아 가며 연속 부여한다. 5시간 부하를 보지 않는 정렬이면 예약 하나를 진
# x 의 r7·남은 양이 y·z 보다 커 둘째도 x 였다.
SP='ONLY(["x","y","z"]) | USE([UA("x"; 0.1; 0.0), UA("y"; 0.1; 0.5), UA("z"; 0.2; 0.5)])'
SP1='ITEMS([LR("r1"; "P0"; "x"; "grant"; RES; true; 1)])'
# sp_seq <필터> — 앞선 부여를 live 임대로 쌓아 가며 세 번 연속 부여한 계정 순서.
sp_seq() {
  local items="" a out="" i=0
  while [ "$i" -lt 3 ]; do
    a=$(decide "$1 | ITEMS([$items])" | jq -r 'if .verdict == "GRANT" then (.account // "") else "" end')
    [ -n "$a" ] || break
    out="${out:+$out }$a"
    items="${items:+$items, }LR(\"r1\"; \"P$i\"; \"$a\"; \"grant\"; RES; true; $((i + 1)))"
    i=$((i + 1))
  done
  printf '%s' "$out"
}
check "쏠림 재현: 몰아 쓰기 연속 부여가 세 그룹에 나뉜다" "$(sp_seq "$SP")" "x y z"
check "쏠림 재현: 쉼 연속 부여가 세 그룹에 나뉜다" "$(sp_seq "del(.phase) | $SP")" "x y z"
expect "쏠림 재현: 5시간 부하가 같은 첫 부여는 주간 키가 정한다" "$(decide "$SP")" \
  '.account == "x" and .order.picked_by == "weekly" and .order.load5_bp == 1000'
expect "쏠림 재현: 몰아 쓰기 둘째 부여는 분산이 정한다" "$(decide "$SP | $SP1")" \
  '.account == "y" and .order.picked_by == "spread" and .order.load5_bp == 1000'
expect "쏠림 재현: 쉼 둘째 부여도 분산이 정한다" "$(decide "del(.phase) | $SP | $SP1")" \
  '.account == "y" and .order.picked_by == "spread" and .order.phase == "rest"'
expect "쏠림 재현: 예약을 진 그룹의 load5 는 사용과 예약의 합이다" "$(decide "$SP | $SP1 | ONLY([\"x\"])")" \
  ".account == \"x\" and .order.picked_by == \"only\" and .order.load5_bp == $((1000 + TR5))"

# 유지. x 는 5시간·주간 모두 비어 있어 분산·주간 키로는 언제나 첫째다. 직전 계정 y 의
# load5 는 3000 으로 문턱 4000 아래이고, z 는 y 와 같다.
AFB='ONLY(["x","y","z"]) | USE([UA("x"; 0.0; 0.0), UA("y"; 0.3; 0.5), UA("z"; 0.3; 0.5)]) | AFON'
for ph in burst rest; do
  if [ "$ph" = burst ]; then pf='.'; else pf='del(.phase)'; fi
  expect "유지 $ph (a): 문턱 아래 직전 계정이 load5·주간 키가 더 나은 계정을 이긴다" \
    "$(decide "$AF_JQ $pf | $AFB | AFF(\"y\"; 60)")" \
    '.account == "y" and .order.picked_by == "affinity" and .order.load5_bp == 3000
     and .order.affinity_account == "y" and .order.affinity_hold_bp == 4000'
  expect "유지 $ph (b): 직전 계정의 load5 가 문턱과 같으면 분산이 정한다" \
    "$(decide "$AF_JQ $pf | $AFB | U5(\"y\"; 0.4) | AFF(\"y\"; 60)")" \
    '.account == "x" and .order.picked_by == "spread" and .order.affinity_account == "y" and .order.affinity_hold_bp == 4000'
  expect "유지 $ph (c): 기록이 TTL 을 지나면 분산이 정한다" \
    "$(decide "$AF_JQ $pf | $AFB | AFF(\"y\"; 3601)")" \
    '.account == "x" and .order.picked_by == "spread" and .order.affinity_account == null'
  expect "유지 $ph (c'): TTL 과 같은 나이는 아직 유효하다" \
    "$(decide "$AF_JQ $pf | $AFB | AFF(\"y\"; 3600)")" '.account == "y" and .order.picked_by == "affinity"'
  expect "유지 $ph (d): TTL 을 지나도 이 런의 live 임대에 있으면 유지한다" \
    "$(decide "$AF_JQ $pf | $AFB | AFF(\"y\"; 3601) | .sticky = [\"y\"]")" \
    '.account == "y" and .order.picked_by == "affinity" and .order.affinity_account == "y"'
  expect "유지 $ph (e): 다른 런의 기록은 무시한다" \
    "$(decide "$AF_JQ $pf | $AFB | AFF(\"y\"; 60) | .affinity.run_id = \"r2\"")" \
    '.account == "x" and .order.affinity_account == null and .order.affinity_hold_bp == 4000'
  expect "유지 $ph (f): 설정에 유지 칸이 없으면 유지가 꺼진다" \
    "$(decide "$AF_JQ $pf | $AFB | AFF(\"y\"; 60) | del(.config.affinity)")" \
    '.account == "x" and .order.picked_by == "spread" and .order.affinity_account == null and .order.affinity_hold_bp == null'
  expect "유지 $ph (g): W7 이 0 보다 큰 다른 계정이 문턱 아래 직전 계정을 이긴다" \
    "$(decide "$AF_JQ $pf | $AFB | .usage.accounts[0] = UW(\"x\"; W(0.0; \$now + 3600); W(0.1; \$now + 3600)) | AFF(\"y\"; 60)")" \
    '.account == "x" and .order.picked_by == "w7" and .order.affinity_account == "y"'
  expect "유지 $ph (g) 대조: 직전 계정이 없으면 W7 이 정한다" \
    "$(decide "$AF_JQ $pf | $AFB | .usage.accounts[0] = UW(\"x\"; W(0.0; \$now + 3600); W(0.1; \$now + 3600))")" \
    '.account == "x" and .order.picked_by == "w7"'
done
expect "유지: 문턱은 상한을 따라 움직인다(6000 의 50%)" "$(decide "$AF_JQ $AFB | AFF(\"y\"; 60) | .config.cap_bp = 6000")" \
  '.order.affinity_hold_bp == 3000'
out=$(decide "$AF_JQ $AFB | AFF(\"y\"; 60) | REQ({event: \"resume\", bound_account: \"y\"})")
expect "유지: 재부착은 근거 칸이 null 이다" "$out" \
  '.verdict == "GRANT" and .basis == "resume-bound" and .order.picked_by == null and .order.load5_bp == null
   and .order.affinity_account == null and .order.affinity_hold_bp == null'

# 기록. 활성 경로의 GRANT 가 런 디렉터리에 직전 계정 기록과 부여 기록 한 줄을 쓰고,
# 같은 계정의 반납이 기록의 시각만 새로 적는다.
tr_affinity_rec_case() {
  local b="$WORK/afr" out out2 rec before after c0 c1 bad
  unset CLAUDE_CONFIG_DIR
  export XDG_STATE_HOME="$b/state" RUN_DIR="$b/run" RUN_PACE_ROOT="$b/pace"
  mkdir -p "$XDG_STATE_HOME" "$RUN_DIR"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  check "기록: 기록이 없으면 gather 의 affinity 는 null" "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.affinity')" null
  out=$(route__resolve_as 1 "$(tr_req)" 2>/dev/null)
  expect "기록: 활성 경로가 a 를 준다" "$out" '.verdict == "GRANT" and .dormant != true and .account == "a"'
  rec=$(cat "$RUN_DIR/route-affinity" 2>/dev/null)
  check "기록: GRANT 뒤 직전 계정 기록의 계정이 봉투의 계정과 같다" \
    "$(printf '%s' "$rec" | jq -r '.account')" "$(printf '%s' "$out" | jq -r '.account')"
  check "기록: 직전 계정 기록의 스키마와 런" "$(printf '%s' "$rec" | jq -c '[.schema, .run_id, (.at_epoch | type)]')" \
    '["cc-cmds-route-affinity v1","r1","number"]'
  check "기록: 부여 기록이 한 줄이다" "$(wc -l < "$RUN_DIR/route-picks.jsonl" | tr -d ' ')" 1
  check "기록: 부여 기록 한 줄의 근거가 봉투의 order 와 같다" \
    "$(jq -c '[.schema, .run_id, .lineage, .event, .basis, .account, .group, .picked_by, .load5_bp, .affinity_account, .affinity_hold_bp,
              .ask_need_bp, .ask_r7_bp, .ask_fits, .ask_avoided, .pressure_bp_h, .five_hour_state, .five_hour_basis,
              .five_hour_mismatch, .reset_loss_bp, .reset_loss_cands, .reset_loss_rate]' "$RUN_DIR/route-picks.jsonl")" \
    "$(printf '%s' "$out" | jq -c '["cc-cmds-route-pick v1", "r1", "S1", "first", .basis, .account, .group,
       .order.picked_by, .order.load5_bp, .order.affinity_account, .order.affinity_hold_bp,
       .order.ask_need_bp, .order.ask_r7_bp, .order.ask_fits, .order.ask_avoided,
       .order.pressure_bp_h, .order.five_hour_state, .order.five_hour_basis, .order.five_hour_mismatch,
       .order.reset_loss_bp, .order.reset_loss_cands, .order.reset_loss_rate]')"
  check "기록: 부여 기록이 리셋 손실 속도 칸을 싣는다" "$(jq -c 'has("reset_loss_rate")' "$RUN_DIR/route-picks.jsonl")" true
  check "기록: 부여 기록이 압력과 5시간 창 상태·근거·어긋남 칸을 싣는다" \
    "$(jq -c '[has("pressure_bp_h"), has("five_hour_state"), has("five_hour_basis"), has("five_hour_mismatch")]' "$RUN_DIR/route-picks.jsonl")" \
    '[true,true,true,true]'
  check "기록: 출하 설정의 implement 부여는 새 기준의 네 칸을 채운다" \
    "$(jq -c '[(.ask_need_bp | type), (.ask_fits | type), (.ask_avoided | type)]' "$RUN_DIR/route-picks.jsonl")" \
    '["number","boolean","array"]'
  check "기록: 후보 하나의 근거는 only 다" "$(printf '%s' "$out" | jq -r '.order.picked_by')" "only"
  check "기록: gather 가 기록을 affinity 로 싣는다" "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.affinity')" "$rec"
  # 같은 계정의 반납. 기록의 시각을 과거로 돌려 두고 반납한다.
  printf '%s\n' "$rec" | jq -c '.at_epoch = 1' > "$RUN_DIR/route-affinity"
  before=$(cat "$RUN_DIR/route-affinity")
  route_lease_release "$RUN_PACE_ROOT/leases" r1 S1 "$(printf '%s' "$out" | jq -r '.nonce')"
  after=$(cat "$RUN_DIR/route-affinity")
  check "기록: 같은 계정의 반납은 at_epoch 만 바꾼다" \
    "$(printf '%s' "$after" | jq -c 'del(.at_epoch)')/$(printf '%s' "$after" | jq -r '.at_epoch > 1')" \
    "$(printf '%s' "$before" | jq -c 'del(.at_epoch)')/true"
  # 계정 하나의 자리는 한 계보만 받으므로 S1 을 반납한 뒤 다음 계보를 부여받는다.
  out2=$(route__resolve_as 1 "$(tr_req | jq -c '.lineage = "S2"')" 2>/dev/null)
  check "기록: 다음 부여의 봉투가 직전 계정과 유지 문턱을 싣는다" \
    "$(printf '%s' "$out2" | jq -c '[.verdict, .account, .order.affinity_account, .order.affinity_hold_bp]')" '["GRANT","a","a",4000]'
  check "기록: 다음 부여가 부여 기록에 한 줄을 더한다" "$(wc -l < "$RUN_DIR/route-picks.jsonl" | tr -d ' ')" 2
  # nonce 가 다른 반납과 다른 계정의 기록 위에서의 반납은 기록을 바꾸지 않는다.
  printf '%s\n' "$rec" | jq -c '.at_epoch = 1' > "$RUN_DIR/route-affinity"
  before=$(cat "$RUN_DIR/route-affinity")
  route_lease_release "$RUN_PACE_ROOT/leases" r1 S2 "not-the-nonce" >/dev/null 2>&1
  check "기록: nonce 가 다른 반납은 기록을 바꾸지 않는다" "$(cat "$RUN_DIR/route-affinity")" "$before"
  printf '%s\n' "$rec" | jq -c '.account = "b" | .at_epoch = 1' > "$RUN_DIR/route-affinity"
  before=$(cat "$RUN_DIR/route-affinity")
  route_lease_release "$RUN_PACE_ROOT/leases" r1 S2 "$(printf '%s' "$out2" | jq -r '.nonce')"
  check "기록: 다른 계정의 반납은 기록을 바꾸지 않는다" "$(cat "$RUN_DIR/route-affinity")/$(count_files "$RUN_PACE_ROOT/leases")" "$before/0"
  # 휴면 봉투는 기록을 쓰지 않는다.
  export RUN_DIR="$b/run-dormant"
  mkdir -p "$RUN_DIR"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  out=$(route__resolve_as 0 "$(tr_req)" 2>/dev/null)
  check "기록: 휴면 봉투는 기록을 쓰지 않는다" \
    "$(printf '%s' "$out" | jq -r '.dormant')/$(ls -A "$RUN_DIR" | tr '\n' ' ')" "true/inventory.json "
  # 깨진 기록은 기록이 없을 때와 같은 판정이다.
  export RUN_DIR="$b/run-corrupt"
  mkdir -p "$RUN_DIR"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  c0=$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c --argjson n "$NOW" '.now = $n | del(.cost_samples)')
  for bad in '{' '{"schema":"cc-cmds-route-affinity v0","run_id":"r1","account":"a","at_epoch":1}' \
             '{"schema":"cc-cmds-route-affinity v1","run_id":"r1","account":7,"at_epoch":1}' \
             '{"schema":"cc-cmds-route-affinity v1","run_id":"r1","account":"a","at_epoch":"1"}' \
             '{"schema":"cc-cmds-route-affinity v1","run_id":"r1","account":"a","at_epoch":1} {}'; do
    printf '%s\n' "$bad" > "$RUN_DIR/route-affinity"
    c1=$(route_gather_context "$(tr_req)" /seat 2>"$b/corrupt.err" | jq -c --argjson n "$NOW" '.now = $n | del(.cost_samples)')
    check "기록: 깨진 기록($bad)은 affinity null 이고 표준 오류가 비어 있다" \
      "$(printf '%s' "$c1" | jq -c '.affinity')/$(wc -c < "$b/corrupt.err" | tr -d ' ')" "null/0"
    check "기록: 깨진 기록($bad)의 판정이 기록 없을 때와 같다" \
      "$(printf '%s' "$c1" | bash "$TR_ROUTE" decide | jq -c 'del(.nonce)')" "$(printf '%s' "$c0" | bash "$TR_ROUTE" decide | jq -c 'del(.nonce)')"
  done
}
tr_in_run "$TR_RUN_SH" tr_affinity_rec_case

# ===========================================================================
# 호스트 보류. 포화 문맥에서 무거운 종류의 `first` 가 임대를 새로 놓는 계정 부여를 받을
# 때, 다른 계보의 살아 있는 무거운 부여가 있으면 그룹 없는 WAIT `host-saturated` 로 바뀐다.
# 나머지 조합은 모두 계정 판정의 답 그대로다. 문맥 `host` 는 pace 상태의 호스트 블록이다.
# ===========================================================================
HS='.host = {saturated: true, ratio_permille: 1350, ncpu: 8, sampled_at_epoch: ($now - 10)}'
HL='.leases.items += [LG("r2"; "W1"; "b"; true) + {stage_kind: "review"}]'
HOLD='.verdict == "WAIT" and .reason == "host-saturated" and .group == null and .account == null
      and .until_epoch == null and .cost == null and .host.ratio_permille == 1350 and .host.ncpu == 8
      and (.host.sampled_at_epoch | type) == "number" and (.nonce // null) == null'
PASS='.verdict == "GRANT" and .reason != "host-saturated"'
expect "호스트 보류: 포화이고 다른 계보의 무거운 부여가 살아 있으면 WAIT host-saturated" "$(decide "$HS | $HL")" "$HOLD"
expect "호스트 보류: 같은 런의 다른 계보도 (라) 에 센다" \
  "$(decide "$HS | .leases.items += [LG(\"r1\"; \"S2\"; \"b\"; true) + {stage_kind: \"lead-fix\"}]")" "$HOLD"
expect "호스트 보류: 리뷰의 첫 파견도 보류한다" "$(decide "$HS | $HL | REQ({kind: \"review\"})")" "$HOLD"
expect "호스트 보류: 리드 수정의 첫 파견도 보류한다" "$(decide "$HS | $HL | REQ({kind: \"lead-fix\"})")" "$HOLD"
HN='.host = {saturated: false, ratio_permille: 500, ncpu: 8, sampled_at_epoch: $now}'
expect "호스트 보류: 포화가 아니면 통과" "$(decide "$HL | $HN")" "$PASS"
expect "호스트 보류: 호스트 문맥이 없으면 통과" "$(decide "$HL")" "$PASS"
for ev in resume crash-retry hollow-retry limit-reclaim first-reject; do
  check "호스트 보류: 사건 $ev 는 통과" \
    "$(decide "$HS | $HL | REQ({event: \"$ev\"})" | jq -r '.reason // "-"')" \
    "$(decide "$HL | REQ({event: \"$ev\"})" | jq -r '.reason // "-"')"
done
for k in design audit shift; do
  expect "호스트 보류: 종류 $k 는 통과" "$(decide "$HS | $HL | REQ({kind: \"$k\"})")" '.reason != "host-saturated"'
done
expect "호스트 보류: 다른 무거운 부여가 없으면 통과" "$(decide "$HS")" "$PASS"
expect "호스트 보류: 죽은 무거운 부여는 세지 않는다" \
  "$(decide "$HS | .leases.items += [LG(\"r2\"; \"W1\"; \"b\"; false) + {stage_kind: \"review\"}]")" "$PASS"
expect "호스트 보류: stage_kind 없는 옛 부여는 세지 않는다" \
  "$(decide "$HS | .leases.items += [LG(\"r2\"; \"W1\"; \"b\"; true)]")" "$PASS"
expect "호스트 보류: 가벼운 종류의 부여는 세지 않는다" \
  "$(decide "$HS | .leases.items += [LG(\"r2\"; \"W1\"; \"b\"; true) + {stage_kind: \"design\"}]")" "$PASS"
expect "호스트 보류: 대기 기록은 세지 않는다" \
  "$(decide "$HS | .leases.items += [LR(\"r2\"; \"W1\"; \"b\"; \"wait\"; null; true; 1) + {stage_kind: \"review\"}]")" "$PASS"
expect "호스트 보류: 자기 계보의 살아 있는 부여를 이어 쥐는 답은 통과" \
  "$(decide "$HS | $HL | .leases.items += [LG(\"r1\"; \"S1\"; \"a\"; true) + {stage_kind: \"implement\"}]")" "$PASS"
expect "호스트 보류: 좌석 답은 통과" \
  "$(decide "$HS | $HL | .inventory.state = \"corrupt\"")" '.reason != "host-saturated"'

tr_host_case() {
  local b="$WORK/host-ctx" t lf
  unset CLAUDE_CONFIG_DIR
  export XDG_STATE_HOME="$b/state" RUN_DIR="$b/run" RUN_PACE_ROOT="$b/pace"
  rm -rf "$b"; mkdir -p "$XDG_STATE_HOME" "$RUN_DIR" "$RUN_PACE_ROOT"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  hst() {  # hst <state.json 내용> — gather 의 host 칸
    printf '%s\n' "$1" > "$RUN_PACE_ROOT/state.json"
    route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.host'
  }
  local now ok
  now=$(date -u +%s)
  ok=$(jq -cn --arg s "$RUN_PACE_SCHEMA" --argjson n "$now" \
    '{schema: $s, computed_at_epoch: $n, host: {state: "ok", saturated: true, ratio_permille: 1350, ncpu: 8, sampled_at_epoch: ($n - 5)}}')
  check "호스트 문맥: 신선한 pace 상태의 호스트 블록을 싣는다" "$(hst "$ok")" \
    "$(jq -cn --argjson n "$now" '{saturated: true, ratio_permille: 1350, ncpu: 8, sampled_at_epoch: ($n - 5)}')"
  check "호스트 문맥: 낡은 pace 상태는 null" \
    "$(hst "$(printf '%s' "$ok" | jq -c --argjson s "$RUN_PACE_STALE_SECONDS" '.computed_at_epoch -= ($s + 1)')")" null
  check "호스트 문맥: 호스트 블록이 ok 가 아니면 null" "$(hst "$(printf '%s' "$ok" | jq -c '.host.state = "unread"')")" null
  check "호스트 문맥: 스키마가 다르면 null" "$(hst "$(printf '%s' "$ok" | jq -c '.schema = "x"')")" null
  check "호스트 문맥: 깨진 상태 파일은 null" "$(hst '{')" null
  rm -f "$RUN_PACE_ROOT/state.json"
  check "호스트 문맥: 상태 파일이 없으면 null" "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.host')" null
  # 부여 기록은 요청 종류를 stage_kind 로 싣는다 — (라) 가 세는 칸이다.
  t="$b/leases"
  txn "$t" 'REQ({kind: "review"})' >/dev/null 2>&1
  lf=""
  for tr_hf in "$t"/*.lease; do
    if [ -f "$tr_hf" ]; then lf=$tr_hf; break; fi
  done
  check "임대 기록: 부여 기록은 요청 종류를 stage_kind 로 싣는다" "$(jq -r '.stage_kind' "$lf" 2>/dev/null)" review
}
tr_in_run "$TR_RUN_SH" tr_host_case

# ===========================================================================
# 5시간 한도 없음과 주간 리셋 압력. 주간 창이 알려진 그룹의 5시간 창은 사용량 행에 5시간
# 값이 없으면(키 부재·null) `unlimited`/`absent`, 사용률 0 이고 비용 표본이 5시간 판독 없는
# 주간 표본뿐이면 `unlimited`/`evidence` 다. 압력 P 와 리셋 손실 L 은 한도 없는 그룹만 받는다.
# 두 단계 모두 W7 다음이 손실 표지(L > 0 이면 0), 손실 계정의 P 이고 그 뒤가 유지다. 손실이
# 없는 계정의 P 는 몰아 쓰기에서 유지 다음·분산 앞, 쉼에서 층·r7 다음·붙든 계정 앞에서 가른다.
# 표본은 구간마다 프레임 2(위생 문턱 3 미만)이고 계정마다 하나라 비용 칸이 서지 않는다 —
# 예약은 주입 설정이 정한다.
# ===========================================================================
UN_JQ='
def ZU($id; $u5; $u7; $s): UW($id; W($u5; $now + 3600); W($u7; $now + $s));
def Z5($id; $u7; $s): ZU($id; 0.0; $u7; $s);
def N5($id; $u7; $s): UW($id; null; W($u7; $now + $s)) | del(.windows.five_hour);
def EVW($u; $r): {u0: $u, u1: $u, r0: $r, r1: $r, n: 2, t0: 0, t1: 0};
def EVS($acct; $i; $ago; $r5):
  ($now - $ago) as $te
  | {schema: "cc-cmds-cost-sample v1", run_id: "ev", lineage: "l", log: "\($acct)-\($i).json", kind: "implement",
     account: $acct, t_start: ($te - 100), t_end: $te, duration_ms: 100000, usd: 1, cli: "x",
     windows: ({seven_day: EVW(0.5; ($now + 86400))} + (if $r5 == null then {} else {five_hour: EVW(0.1; $r5)} end))};
def EVON($xs): .config.cost = {max_age_s: 604800, max_n: 40, min_n: 3, floor: {five_hour: 0.01, seven_day: 0.005},
                               hygiene: {min_frames: 3, min_cover: 0.5}}
  | .cost_samples = ([$xs[] | tojson] | join("\n"));
def EV($ids): EVON([$ids[] | EVS(.; 0; 1000; null)]);
def FR5($acct; $r): .frames += [{account: $acct, observed_at_epoch: ($now - 60), windows: {five_hour: {u: 0, resets_at: $r}}}];
def FR7($acct; $u): .frames += [{account: $acct, observed_at_epoch: ($now - 60), windows: {seven_day: {u: $u, resets_at: ($now + 86400)}}}];
def L3($acct): ITEMS([LG("r7"; "X#1"; $acct; true), LG("r8"; "X#1"; $acct; true), LG("r9"; "X#1"; $acct; true)]);
def FL($s): . + {five_hour_limit: {state: $s, source: "auto"}};
'
# g5 <필터> <그룹> — 분류가 낸 그룹 5시간 창의 `상태/근거`.
g5() {
  classify "$UN_JQ $1" | jq -r --arg g "$2" '[.groups[] | select(.group == $g) | .windows.five_hour | "\(.state)/\(.basis // "-")"] | .[0]'
}
# g5m <필터> <그룹> — 분류가 낸 그룹 5시간 창의 `상태/근거/어긋남`.
g5m() {
  classify "$UN_JQ $1" | jq -r --arg g "$2" \
    '[.groups[] | select(.group == $g) | .windows.five_hour | "\(.state)/\(.basis // "-")/\(.mismatch // "-")"] | .[0]'
}
ulwhy() { classify "$LJ $UN_JQ $1" | jq -r '[.accounts[] | select(.id == "cc") | .lend.why] | .[0] | tostring'; }
# un_jq <필터> <jq 식> — route.sh 의 jq 정의 위에서 문맥 하나로 식을 계산한다.
un_jq() { ctx "$UN_JQ $1" | ( . "$TR_ROUTE"; jq -c --arg schema "$LEASE_SCHEMA" "$(route__jq_lib) $2" ); }
# un_reval <필터> <예약 JSON> — 문맥의 임대 표 위에서 r1/S1 의 a 기록을 다시 검사한 종료 코드.
un_reval() {
  local c rc=0
  c=$(ctx "$UN_JQ $1")
  ( . "$TR_ORCH/liveness.sh"; . "$TR_ROUTE"
    route__revalidate "$c" "$(printf '%s' "$c" | jq -c '.leases')" \
      "{\"run_id\":\"r1\",\"lineage\":\"S1\",\"account\":\"a\",\"nonce\":\"n-x\",\"reservation_bp\":$2}" ) || rc=$?
  printf '%s' "$rc"
}
# un_seq <필터> — 앞선 부여를 다른 런의 live 임대(그 부여의 예약)로 쌓으며 세 번 연속 부여한
# `계정:picked_by` 순서.
un_seq() {
  local items="" out="" i=0 env a res
  while [ "$i" -lt 3 ]; do
    env=$(decide "$UN_JQ $1 | ITEMS([$items])")
    a=$(printf '%s' "$env" | jq -r 'if .verdict == "GRANT" then "\(.account):\(.order.picked_by)" else "" end')
    [ -n "$a" ] || break
    out="${out:+$out }$a"
    res=$(printf '%s' "$env" | jq -c '.reservation_bp')
    items="${items:+$items, }LR(\"q$i\"; \"P$i\"; \"${a%%:*}\"; \"grant\"; $res; true; $((i + 1)))"
    i=$((i + 1))
  done
  printf '%s' "$out"
}

# 1. 11-01 함대. u1–u7 의 5시간 사용률 0, 주간 사용률·리셋까지 시간은 11-01 값(9.2h 는
# 33120초 등)이다. 표본 증거로 일곱 그룹 모두 `unlimited`/`evidence` 다. 부여당 예약은
# 5시간 3000·주간 1200(TK7 3 × 400) 이다. 예약 없는 P 는 u5 435, u7 208 이고, u5 가 두 부여의
# 주간 2400 을 지면 P 가 round(1600 × 3600 / 33120) = 174 로 u7 아래가 된다. 그때 u5 의 입회
# 합은 주간 6000 + 2400 + 1200 = 9600, 5시간 0 + 6000 + 3000 = 9000 이라 둘 다 여유 안이다 —
# 셋째 부여의 u7 은 입회 실패가 아니라 압력으로 골라진다. u1·u2 는 리셋 손실 L 이 0 이고
# u3–u7 은 L > 0(예약 둘을 진 u5 도 1252)이라, 손실 계정끼리 P 가 두 단계 모두에서 가른다.
UN11='ONLY(["u1","u2","u3","u4","u5","u6","u7"])
  | USE([Z5("u1"; 0.26; 544320), Z5("u2"; 0.03; 591120), Z5("u3"; 0.16; 457920), Z5("u4"; 0.12; 270720),
         Z5("u5"; 0.60; 33120), Z5("u6"; 0.11; 461520), Z5("u7"; 0.35; 112320)])
  | .config.c.seven_day.default = 0.04'
UN11E="$UN11 | EV([\"u1\",\"u2\",\"u3\",\"u4\",\"u5\",\"u6\",\"u7\"])"
out=$(decide "$UN_JQ $UN11E")
expect "11-01 몰아 쓰기: 첫 부여는 u2 가 아니라 u5 이고 압력이 정한다" "$out" \
  '.verdict == "GRANT" and .account == "u5" and .account != "u2" and .order.picked_by == "pressure"
   and .order.pressure_bp_h == 435 and .order.five_hour_state == "unlimited" and .order.five_hour_basis == "evidence"
   and .reservation_bp == {five_hour: 3000, seven_day: 1200} and .admitted_as == "known"'
check "11-01 몰아 쓰기: 예약이 쌓이면 u5, u5 다음 u7 이고 셋 모두 압력이 정한다" "$(un_seq "$UN11E")" \
  "u5:pressure u5:pressure u7:pressure"
UN11K="ITEMS([LR(\"q0\"; \"P0\"; \"u5\"; \"grant\"; {five_hour: 3000, seven_day: 1200}; true; 1), LR(\"q1\"; \"P1\"; \"u5\"; \"grant\"; {five_hour: 3000, seven_day: 1200}; true; 2)])"
expect "11-01 몰아 쓰기: 셋째 부여의 u7 은 P 208 이다" "$(decide "$UN_JQ $UN11E | $UN11K")" \
  '.account == "u7" and .order.picked_by == "pressure" and .order.pressure_bp_h == 208'
expect "11-01 몰아 쓰기: 셋째 부여 앞의 u5 는 P 174 이다" "$(decide "$UN_JQ $UN11E | $UN11K | ONLY([\"u5\"])")" \
  '.account == "u5" and .order.picked_by == "only" and .order.pressure_bp_h == 174'
expect "11-01 몰아 쓰기: 셋째 부여 앞의 u5 도 입회한다(주간 합 9600)" "$(admit1 "$UN_JQ $UN11E | $UN11K" u5)" \
  '.admitted == true and .failed == [] and .reservation_bp == {five_hour: 3000, seven_day: 1200}'
check "11-01: 셋째 부여 앞 u5 의 입회 합" "$((6000 + 2 * 1200 + 1200))/$((0 + 2 * 3000 + 3000))" "9600/9000"
out=$(decide "$UN_JQ del(.phase) | $UN11E")
expect "11-01 쉼: 첫 부여도 손실 계정끼리 P 가 골라 u5 이다" "$out" \
  '.order.phase == "rest" and .account == "u5" and .order.picked_by == "pressure"'

# 2. 5시간 창이 빠진 계정. 키를 지운 행과 null 행 모두 그 그룹에 다른 런의 live 임대가 있어도
# 입회하고 `admitted_as` 가 known 이다. 대여 등록 행이면 window-stale 로 거절되지 않는다.
for v in 'N5("a"; 0.5; 86400)|키 부재' 'UW("a"; null; W(0.5; $now + 86400))|null'; do
  out=$(decide "$UN_JQ ONLY([\"a\"]) | USE([${v%|*}]) | ITEMS([LG(\"r0\"; \"X#1\"; \"a\"; true)])")
  expect "5시간 ${v##*|}: live 임대가 있어도 다음 단계가 known 으로 입회한다" "$out" \
    '.verdict == "GRANT" and .account == "a" and .admitted_as == "known"
     and .order.five_hour_state == "unlimited" and .order.five_hour_basis == "absent"'
done
check "5시간 키 부재: 대여 등록 행은 window-stale 이 아니다" "$(ulwhy 'UBLK | CCX(del(.windows.five_hour))')" null
check "5시간 null: 대여 등록 행은 window-stale 이 아니다" "$(ulwhy 'UBLK | CCX(.windows.five_hour = null)')" null
expect "5시간 키 부재: 대여 등록 행에 GRANT" "$(decide "$LJ $UN_JQ UBLK | CCX(del(.windows.five_hour))")" \
  '.verdict == "GRANT" and .account == "cc"'

# 3. 판별 경계.
UNO='ONLY(["a","b"]) | USE([N5("a"; 0.5; 86400) + {org_hash: "o"}, N5("b"; 0.5; 86400) + {org_hash: "o"}])'
check "경계 대조: 같은 조직의 두 행 모두 5시간 키가 없으면 한도 없음" "$(g5 "$UNO" org:o)" "unlimited/absent"
check "경계: 같은 조직의 한 행에만 5시간 키가 없으면 한도 없음이 아니다" \
  "$(g5 'ONLY(["a","b"]) | USE([N5("a"; 0.5; 86400) + {org_hash: "o"}, (UA("b"; 0.0; 0.5) | .windows.five_hour.observed_at_epoch = ($now - 7200)) + {org_hash: "o"}])' org:o)" \
  "unknown/-"
check "경계: 사용량 행 없이 프레임만으로 주간이 알려진 그룹은 한도 없음이 아니다" "$(g5 'ONLY(["a"]) | USE([]) | FR7("a"; 0.5)' acct:a)" "unknown/-"
check "경계: 사용률이 수가 아닌 5시간 창은 표본 증거가 있어도 unknown" \
  "$(g5 'ONLY(["a"]) | USE([UW("a"; (W(0.0; $now + 3600) | .utilization = "x"); W(0.5; $now + 86400))]) | EV(["a"])' acct:a)" "unknown/-"
check "경계: 사용률이 수가 아닌 대여 등록 행은 window-unknown" \
  "$(ulwhy 'UBLK | CCX(.windows.five_hour.utilization = "x") | EV(["cc"])')" "window-unknown"
out=$(decide "$UN_JQ ONLY([\"a\"]) | USE([Z5(\"a\"; 0.5; 86400)]) | EVON([EVS(\"a\"; 0; 8 * 86400; null)])")
expect "경계: 7일을 넘겼지만 보존 안인 표본만 있는 그룹은 표본 증거로 한도 없음이고 P 를 받는다" "$out" \
  '.order.five_hour_state == "unlimited" and .order.five_hour_basis == "evidence" and .order.pressure_bp_h == 208'
check "경계: 5시간 값이 수(0)인 행은 한도 없음이 아니다" "$(g5 'ONLY(["a"]) | USE([UW("a"; 0; W(0.5; $now + 86400))])' acct:a)" "unknown/-"
check "경계: windows 가 없는 신선한 행은 한도 없음이 아니다" \
  "$(g5 'ONLY(["a"]) | USE([{id: "a", config_dir: "/h/.claude-a", login: "ok", status: "allowed"}]) | FR7("a"; 0.5)' acct:a)" "unknown/-"
check "경계: 사용량 행에 5시간 키가 없어도 프레임에 5시간 판독이 있으면 한도 없음이 아니다" \
  "$(g5 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400)]) | FR5("a"; ($now + 3600))' acct:a)" "known/-"
UNZ='ONLY(["a"]) | USE([Z5("a"; 0.5; 86400)])'
check "경계 대조: 주간 표본 하나면 표본 증거로 한도 없음" "$(g5 "$UNZ | EVON([EVS(\"a\"; 0; 1000; null)])" acct:a)" "unlimited/evidence"
check "경계: 끝 시각이 같은 두 표본 중 하나에만 5시간 창이 있으면 한도 있음" \
  "$(g5 "$UNZ | EVON([EVS(\"a\"; 0; 1000; null), EVS(\"a\"; 1; 1000; (\$now - 10))])" acct:a)" "known/-"
check "경계: 앞선 표본의 5시간 해제 시각이 아직이면 한도 있음" \
  "$(g5 "$UNZ | EVON([EVS(\"a\"; 0; 1000; null), EVS(\"a\"; 1; 2000; (\$now + 600))])" acct:a)" "known/-"
check "경계: 앞선 표본의 5시간 해제 시각이 지났으면 한도 없음" \
  "$(g5 "$UNZ | EVON([EVS(\"a\"; 0; 1000; null), EVS(\"a\"; 1; 2000; (\$now - 600))])" acct:a)" "unlimited/evidence"

# 4. 건너뛰는 자리. 세 임대가 5시간 9000·주간 7200 을 지고, 기록 하나가 3000·2400 을 더한다.
check "건너뛰기: 한도 없음(absent) 그룹의 live 임대는 5시간 합이 넘쳐도 재검증을 통과한다" \
  "$(un_reval 'ONLY(["a"]) | USE([N5("a"; 0.0; 86400)]) | L3("a")' "$RES_JSON")" 0
check "건너뛰기: 리셋권이 덮는 창을 바꿀 때 한도 없음(absent) 창은 그대로다" \
  "$(un_jq 'ONLY(["a"]) | USE([N5("a"; 0.9; 86400)]) | L3("a")' \
     'rt_prep($schema) as $p | $p.groups["acct:a"] as $G | [rt_admit_core($p.c; $G; null).admitted, rt_press_ok($p.c; $G; "both")]')" \
  '[false,true]'
expect "건너뛰기: 몰아 쓰기의 remaining_bp 는 주간 여유다" "$(classify "$UN_JQ ONLY([\"a\"]) | USE([N5(\"a\"; 0.5; 86400)])")" \
  '[.accounts[] | select(.id == "a") | .remaining_bp] == [5000]'
out=$(decide "$UN_JQ .inventory.accounts = [A(\"p\") + {unattended: \"disabled\", publish_only: true}] | .seat.lane = \"p\"
     | .borrow = {state: \"none\"} | USE([N5(\"p\"; 0.5; 86400)])")
expect "건너뛰기: 5시간 키가 없는 발행 전용 행은 window-unknown 으로 막히지 않는다" "$out" \
  '.verdict == "GRANT" and .account == "p"'

# 5. 회귀.
expect "회귀 (가): 5시간 사용률이 0 보다 크면 표본 증거가 있어도 cap 과 5시간 여유가 걸린다" \
  "$(admit1 "$UN_JQ ONLY([\"a\"]) | USE([UA(\"a\"; 0.85; 0.1)]) | EV([\"a\"])")" \
  '.admitted == false and .failed == ["five_hour", "cap"]'
check "회귀 (가): 그 그룹은 한도 있음" "$(g5 'ONLY(["a"]) | USE([UA("a"; 0.85; 0.1)]) | EV(["a"])' acct:a)" "known/-"
out=$(decide "$UN_JQ $UN11")
expect "회귀 (라): 표본이 없으면 사용률 0 인 계정도 한도 있음이고 P 가 0 이다" "$out" \
  '.order.five_hour_state == "known" and .order.five_hour_basis == null and .order.pressure_bp_h == 0'
check "회귀 (라): 표본이 없으면 순서와 picked_by 가 사용률이 0 보다 큰 함대와 같다" \
  "$(printf '%s' "$out" | jq -c '[.account, .order.picked_by]')" \
  "$(decide "$UN_JQ $UN11 | .usage.accounts |= map(.windows.five_hour.utilization = 0.0001)" | jq -c '[.account, .order.picked_by]')"
check "회귀 (라): 표본이 없으면 연속 부여도 사용률이 0 보다 큰 함대와 같다" "$(un_seq "$UN11")" \
  "$(un_seq "$UN11 | .usage.accounts |= map(.windows.five_hour.utilization = 0.0001)")"
expect "회귀: 주간 창까지 없으면 unknown-concurrency" \
  "$(decide "$UN_JQ ONLY([\"a\"]) | USE([UW(\"a\"; null; null)]) | ITEMS([LG(\"r0\"; \"X#1\"; \"a\"; true)])")" \
  '.verdict == "WAIT" and .reason == "unknown-concurrency"'
expect "회귀: 한도 있는 계정의 W7 > 0 이 한도 없는 계정의 P 보다 앞선다" \
  "$(decide "$UN_JQ ONLY([\"x\",\"y\"]) | USE([UW(\"x\"; W(0.1; \$now + 3600); W(0.1; \$now + 3600)), N5(\"y\"; 0.5; 36000)])")" \
  '.account == "x" and .order.picked_by == "w7" and .order.five_hour_state == "known"'
expect "회귀: W7 = 0 인 한도 있는 계정은 리셋 손실이 있는 한도 없는 계정 뒤다" \
  "$(decide "$UN_JQ ONLY([\"x\",\"y\"]) | USE([UA(\"x\"; 0.1; 0.0), N5(\"y\"; 0.5; 36000)])")" \
  '.account == "y" and .order.picked_by == "reset-loss" and .order.pressure_bp_h == 500'
check "회귀: 가장 최근 표본에 5시간 창이 있으면 더 오래된 표본에 없어도 한도 있음" \
  "$(g5 "$UNZ | EVON([EVS(\"a\"; 0; 1000; (\$now - 10)), EVS(\"a\"; 1; 2000; null)])" acct:a)" "known/-"

# 6. 표본 증거의 범위. 표본 증거(evidence) 그룹은 정렬에서만 한도 없음이고, 5시간 검사는
# 사용률 0 인 창으로 그대로 받는다. 같은 상태의 absent 그룹은 건너뛴다.
expect "표본 증거: W7 이 0 이라 W7 이 컸을 한도 없는 계정 대신 P 가 큰 계정이다" \
  "$(decide "$UN_JQ ONLY([\"x\",\"y\"]) | USE([Z5(\"x\"; 0.1; 3600), N5(\"y\"; 0.0; 1800)]) | EV([\"x\"])")" \
  '.account == "y" and .order.picked_by == "pressure"'
expect "표본 증거 대조: 같은 x 가 한도 있음이면 W7 이 정한다" \
  "$(decide "$UN_JQ ONLY([\"x\",\"y\"]) | USE([Z5(\"x\"; 0.1; 3600), N5(\"y\"; 0.0; 1800)])")" \
  '.account == "x" and .order.picked_by == "w7"'
expect "표본 증거: live 임대의 5시간 합이 여유를 넘으면 입회하지 않는다" \
  "$(admit1 "$UN_JQ ONLY([\"a\"]) | USE([Z5(\"a\"; 0.0; 86400)]) | EV([\"a\"]) | L3(\"a\")")" \
  '.admitted == false and .failed == ["five_hour"]'
expect "표본 증거 대조: 같은 상태의 absent 그룹은 입회한다" \
  "$(admit1 "$UN_JQ ONLY([\"a\"]) | USE([N5(\"a\"; 0.0; 86400)]) | L3(\"a\")")" \
  '.admitted == true and .admitted_as == "known" and .failed == []'
check "표본 증거: live 임대의 5시간 합이 여유를 넘으면 재검증이 거절한다" \
  "$(un_reval 'ONLY(["a"]) | USE([Z5("a"; 0.0; 86400)]) | EV(["a"]) | L3("a")' "$RES_JSON")" 1
check "표본 증거: 대여 등록 행은 five-hour-cap 이 걸린다" \
  "$(ulwhy 'UBLK | CCX(.windows.five_hour.utilization = 0) | EV(["cc"]) | ITEMS([LG("r0"; "X#1"; "cc"; true)])')" "five-hour-cap"
check "표본 증거 대조: 같은 상태의 absent 대여 등록 행은 five-hour-cap 을 건너뛴다" \
  "$(ulwhy 'UBLK | CCX(del(.windows.five_hour)) | ITEMS([LG("r0"; "X#1"; "cc"; true)])')" null
UNR='ITEMS([LG("r7"; "X#1"; "a"; true), LG("r8"; "X#1"; "a"; true)])'
expect "표본 증거: 몰아 쓰기의 remaining_bp 는 5시간 여유를 포함한다" \
  "$(classify "$UN_JQ ONLY([\"a\"]) | USE([Z5(\"a\"; 0.1; 86400)]) | EV([\"a\"]) | $UNR")" \
  '[.accounts[] | select(.id == "a") | .remaining_bp] == [4000]'
expect "표본 증거 대조: absent 그룹의 remaining_bp 는 주간 여유다" \
  "$(classify "$UN_JQ ONLY([\"a\"]) | USE([N5(\"a\"; 0.1; 86400)]) | $UNR")" \
  '[.accounts[] | select(.id == "a") | .remaining_bp] == [4200]'
check "표본 증거: 리셋권이 덮는 창을 바꿀 때 evidence 창은 사용률 0 으로 검사를 받는다" \
  "$(un_jq 'ONLY(["a"]) | USE([Z5("a"; 0.9; 86400)]) | EV(["a"]) | L3("a")' \
     'rt_prep($schema) as $p | $p.groups["acct:a"] as $G | [$G.windows.five_hour.basis, rt_press_ok($p.c; $G; "both")]')" \
  '["evidence",false]'

# 7. 유지(D8 꼴). y 는 직전 계정이고 두 live 임대가 5시간 6000(문턱 4000 이상)·주간 4800 을
# 진다. x 는 P 가 더 크고 따로 입회한다. 리셋 손실은 x 4684·y 259 로 둘 다 0 보다 커서,
# 손실 계정끼리 P(x 500 대 y 32)가 유지보다 먼저 가른다.
UNA='ITEMS([LG("r7"; "X#1"; "y"; true), LG("r8"; "X#1"; "y"; true)]) | AFON | AFF("y"; 60)'
expect "유지: 한도 없는 직전 계정도 둘 다 손실 계정이면 P 가 큰 계정에 진다" \
  "$(decide "$AF_JQ $UN_JQ ONLY([\"x\",\"y\"]) | USE([N5(\"x\"; 0.5; 36000), N5(\"y\"; 0.2; 360000)]) | $UNA")" \
  '.account == "x" and .order.picked_by == "pressure" and .order.affinity_account == "y"'
expect "유지 대조: 같은 load5 의 한도 있는 직전 계정은 유지가 풀린다" \
  "$(decide "$AF_JQ $UN_JQ ONLY([\"x\",\"y\"]) | USE([UA(\"x\"; 0.0; 0.5), UA(\"y\"; 0.0; 0.2)]) | $UNA")" \
  '.account == "x" and .order.picked_by == "spread" and .order.affinity_account == "y"'

# 8. 쉼 키. 리셋 손실 계정은 쉼에서도 층·r7 보다 앞선다. 손실이 없는 계정끼리는 층·r7 이
# P 보다 앞서고, 그 앞 키가 모두 같을 때만 P 가 가른다. 아래 x 는 L 0, y 는 L 4684 다.
UNP='ONLY(["x","y"]) | USE([N5("x"; 0.2; 540000), N5("y"; 0.5; 36000)])'
expect "쉼 키: P 와 층·r7 이 엇갈려도 리셋 손실 계정이 고른다" "$(decide "$UN_JQ del(.phase) | $UNP")" \
  '.order.phase == "rest" and .account == "y" and .order.picked_by == "reset-loss"'
expect "쉼 키 대조: 몰아 쓰기에서도 같은 둘에서 리셋 손실 계정이 고른다" "$(decide "$UN_JQ $UNP")" \
  '.account == "y" and .order.picked_by == "reset-loss"'
expect "쉼 키: W7·load5·층·r7 이 같으면 P 가 큰 계정이고 picked_by 는 pressure" \
  "$(decide "$UN_JQ del(.phase) | ONLY([\"x\",\"y\"]) | USE([N5(\"x\"; 0.5; 72000), N5(\"y\"; 0.5; 36000)])")" \
  '.order.phase == "rest" and .account == "y" and .order.picked_by == "pressure" and .order.pressure_bp_h == 500'

# 8b. 리셋 손실. 11-24 함대 — u4 는 리셋 15시간 앞 주간 88%, u3 는 리셋 65시간 앞 64% 이고
# 이 런이 u3 에 붙어 다른 런의 live 임대 하나(주간 1200)를 u3 에 진다. 리셋 손실 L 은 이번 주
# 평균 속도로 리셋까지 쓰면 남는 몫이라 u4 337, u3 0 이고, 손실 계정 u4 가 붙듦을 깬다.
# u4 가 95% 면 L 0 이라 지금 순서(붙듦)로 돌아간다. 붙듦 없이 u3 가 53% 면 둘 다 손실
# 계정(u3 1355, u4 337)이고 P(u4 80, u3 72)가 가른다. 부여당 주간 예약은 주입 설정으로
# 300(TK7 3 × 100)이라 95% 인 u4 도 입회한다 — 기본 예약 2400 이면 88% 인 u4 가 입회하지 못한다.
UNC='.config.c.seven_day.default = 0.01'
UNL="ONLY([\"u3\",\"u4\"]) | USE([Z5(\"u3\"; 0.64; 234000), Z5(\"u4\"; 0.88; 54000)]) | EV([\"u3\",\"u4\"]) | ITEMS([LG(\"r7\"; \"X#1\"; \"u3\"; true)]) | AFON | AFF(\"u3\"; 60) | $UNC"
for ph in burst rest; do
  if [ "$ph" = burst ]; then pf='.'; else pf='del(.phase)'; fi
  expect "리셋 손실 $ph (가): 리셋이 가까운 손실 계정 u4 가 붙든 u3 를 이긴다" \
    "$(decide "$AF_JQ $UN_JQ $pf | $UNL")" \
    '.verdict == "GRANT" and .account == "u4" and .order.picked_by == "reset-loss" and .order.affinity_account == "u3"
     and .order.reset_loss_bp == 337 and .order.reset_loss_cands == {u4: 337}'
  expect "리셋 손실 $ph (나): u4 의 손실이 0 이면 붙듦이 u3 를 지킨다" \
    "$(decide "$AF_JQ $UN_JQ $pf | ${UNL/0.88/0.95}")" \
    '.account == "u3" and .order.picked_by == "affinity" and .order.reset_loss_bp == 0 and .order.reset_loss_cands == {}'
  expect "리셋 손실 $ph (다): 손실 계정 둘이면 P 가 붙듦보다 앞선다" \
    "$(decide "$AF_JQ $UN_JQ $pf | ONLY([\"u3\",\"u4\"]) | USE([Z5(\"u3\"; 0.53; 234000), Z5(\"u4\"; 0.88; 54000)]) | EV([\"u3\",\"u4\"]) | AFON | AFF(\"u3\"; 60) | $UNC")" \
    '.account == "u4" and .order.picked_by == "pressure" and .order.pressure_bp_h == 80
     and .order.reset_loss_cands == {u3: 1355, u4: 337}'
done
check "리셋 손실 (라): 이번 주에 지난 시간이 0 이면 L 0" \
  "$(un_jq 'ONLY(["a"]) | USE([N5("a"; 0.0; 604800)])' 'rt_prep($schema) as $p | rt_loss7($p.c; $p.groups["acct:a"]; 10000)')" 0
check "리셋 손실 (라): 이번 주에 1초 지나고 사용 0 이면 L 은 창 끝 전부" \
  "$(un_jq 'ONLY(["a"]) | USE([N5("a"; 0.0; 604799)])' 'rt_prep($schema) as $p | rt_loss7($p.c; $p.groups["acct:a"]; 10000)')" 10000
check "리셋 손실 (라): 주간 창을 모르는 그룹은 L 0" \
  "$(un_jq 'ONLY(["a"]) | USE([UW("a"; null; null)])' 'rt_prep($schema) as $p | [$p.groups["acct:a"].windows.seven_day.state, rt_loss7($p.c; $p.groups["acct:a"]; 10000)]')" \
  '["unknown",0]'
expect "리셋 손실 (라): 한도 있는 그룹의 부여는 L 을 세지 않는다" \
  "$(decide "$UN_JQ ONLY([\"a\"]) | USE([UA(\"a\"; 0.1; 0.1)])")" \
  '.verdict == "GRANT" and .order.reset_loss_bp == null and .order.reset_loss_cands == {} and .order.reset_loss_rate == {}'

# 8c. 최근 속도의 리셋 손실. 같은 함대에서 u4 가 주간 93%·리셋 61200초(17시간) 뒤이면 주 평균
# 속도로는 L 0 이지만, 25200초 전에도 93% 였던(쉬던) 기준점이 있으면 최근 속도 0 으로 L 700 이
# 되어 손실 계정 u4 가 붙든 u3 를 이긴다. 기준점이 없거나, 다른 주의 것이거나, 창 안의 것뿐이면
# 주 평균 속도의 답(붙듦 u3)이다.
UNR="${UNL/0.88; 54000/0.93; 61200}"
for ph in burst rest; do
  if [ "$ph" = burst ]; then pf='.'; else pf='del(.phase)'; fi
  expect "리셋 손실 $ph (마): 쉬던 기준점이 있으면 최근 속도 0 으로 u4 가 붙든 u3 를 이긴다" \
    "$(decide "$AF_JQ $UN_JQ $pf | $UNR | HIST(\"u4\"; 0.93; 61200; 25200)")" \
    '.verdict == "GRANT" and .account == "u4" and .order.picked_by == "reset-loss" and .order.affinity_account == "u3"
     and .order.reset_loss_bp == 700 and .order.reset_loss_cands == {u4: 700}
     and .order.reset_loss_rate.u4 == {source: "recent", bp_h: 0}'
  expect "리셋 손실 $ph (바): 이력이 없으면 주 평균 속도의 답이다" \
    "$(decide "$AF_JQ $UN_JQ $pf | $UNR")" \
    '.account == "u3" and .order.picked_by == "affinity" and .order.reset_loss_bp == 0 and .order.reset_loss_cands == {}
     and .order.reset_loss_rate.u4.source == "week"'
  expect "리셋 손실 $ph (사): 기준점이 다른 주의 것뿐이면 주 평균 속도의 답이다" \
    "$(decide "$AF_JQ $UN_JQ $pf | $UNR | HIST(\"u4\"; 0.93; (61200 - 604800); 25200)")" \
    '.account == "u3" and .order.picked_by == "affinity" and .order.reset_loss_bp == 0 and .order.reset_loss_cands == {}
     and .order.reset_loss_rate.u4.source == "week"'
  expect "리셋 손실 $ph (사): 기준점이 창 안의 것뿐이면 주 평균 속도의 답이다" \
    "$(decide "$AF_JQ $UN_JQ $pf | $UNR | HIST(\"u4\"; 0.93; 61200; 10800)")" \
    '.account == "u3" and .order.picked_by == "affinity" and .order.reset_loss_bp == 0 and .order.reset_loss_cands == {}
     and .order.reset_loss_rate.u4.source == "week"'
done
check "리셋 손실 (사): 다른 그룹의 기준점은 쓰지 않는다" \
  "$(un_jq "$AF_JQ $UNR | HIST(\"u4\"; 0.93; 61200; 25200) | .history.u4.org_hash = \"other\"" \
           'rt_prep($schema) as $p | rt_rate7($p.c; $p.groups["acct:u4"]) | .source')" '"week"'
check "리셋 손실 (사): 기준점보다 사용률이 줄었으면 속도는 0 이다" \
  "$(un_jq "$AF_JQ $UNR | HIST(\"u4\"; 0.95; 61200; 25200)" \
           'rt_prep($schema) as $p | rt_rate7($p.c; $p.groups["acct:u4"])')" '{"source":"recent","bp_s":0}'
check "리셋 손실 (사): 최근 속도는 기준점부터 지금까지의 기울기다" \
  "$(un_jq "$AF_JQ $UNR | HIST(\"u4\"; 0.86; 61200; 25200)" \
           'rt_prep($schema) as $p | rt_rate7($p.c; $p.groups["acct:u4"]) | [.source, ((.bp_s * 3600) | round)]')" '["recent",100]'

# 8d. 사용 이력 판독기. t = now - 21600 의 UTC 날짜 파일과 그 전날 파일만 읽고, 깨진 줄·다른
# 스키마 줄·창 안 줄을 건너뛰어 계정마다 창 밖에서 가장 늦은 줄 하나를 문맥 `history` 로 싣는다.
tr_history_case() {
  local b="$WORK/hist-ctx" hd now t dt dp d2 got want
  unset CLAUDE_CONFIG_DIR
  export XDG_STATE_HOME="$b/state" RUN_DIR="$b/run" RUN_PACE_ROOT="$b/pace"
  rm -rf "$b"; mkdir -p "$XDG_STATE_HOME" "$RUN_DIR" "$RUN_PACE_ROOT"
  tr_write_inv valid "$RUN_DIR/inventory.json"
  check "이력 판독: 디렉터리가 없으면 문맥 history 는 빈 객체" \
    "$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.history')" '{}'
  hd="$XDG_STATE_HOME/cc-lane/usage-history"
  mkdir -p "$hd"
  check "이력 판독: 날짜 파일이 없으면 빈 객체" "$(route_history_read "$(date -u +%s)")" '{}'
  now=$(date -u +%s)
  t=$((now - 21600))
  dt=$(jq -rn --argjson t "$t" '$t | strftime("%Y-%m-%d")')
  dp=$(jq -rn --argjson t "$t" '$t - 86400 | strftime("%Y-%m-%d")')
  d2=$(jq -rn --argjson t "$t" '$t - 172800 | strftime("%Y-%m-%d")')
  hl() {  # hl <계정> <u> <관측 시각> [schema] — 이력 줄 하나
    jq -cn --arg a "$1" --argjson u "$2" --argjson o "$3" --arg s "${4:-cc-lane-usage-history v1}" --argjson r "$((now + 86400))" \
      '{schema: $s, at: ($o | floor), account: $a, org_hash: "h", status: "allowed",
        five_hour: null, seven_day: {u: $u, resets_at: $r, observed_at: $o}}'
  }
  {
    hl a 0.10 $((t - 90000))
    hl b 0.20 $((t - 86400 - 60))
  } >> "$hd/$dp.jsonl"
  {
    hl a 0.30 $((t - 600))
    printf '{"schema":"cc-lane-usage-hist\n'
    hl a 0.35 $((t - 300)) 'other v9'
    hl a 0.40 $((t + 600))
    hl b 0.25 $((t + 60))
  } >> "$hd/$dt.jsonl"
  hl c 0.50 $((t - 172800)) >> "$hd/$d2.jsonl"
  want=$(jq -cn --argjson t "$t" --argjson r "$((now + 86400))" \
    '{a: {org_hash: "h", u: 0.30, resets_at: $r, observed_at: ($t - 600)},
      b: {org_hash: "h", u: 0.20, resets_at: $r, observed_at: ($t - 86400 - 60)}}')
  got=$(route_gather_context "$(tr_req)" /seat 2>/dev/null | jq -c '.history')
  check "이력 판독: 계정마다 창 밖에서 가장 늦은 줄 하나(깨진 줄·다른 스키마·창 안·그끄저께 파일 제외)" "$got" "$want"
}
tr_in_run "$TR_RUN_SH" tr_history_case

# 9. 기록. rt_new 밖의 부여(재부착)는 세 칸이 null 이다. 한도 있음·absent·evidence 는 위
# 사례들의 봉투가 싣는다.
out=$(decide "$UN_JQ ONLY([\"a\"]) | USE([N5(\"a\"; 0.5; 86400)]) | REQ({event: \"resume\", bound_account: \"a\"})")
expect "기록: 재부착 부여는 압력과 5시간 창 칸이 null 이다" "$out" \
  '.verdict == "GRANT" and .basis == "resume-bound"
   and .order.pressure_bp_h == null and .order.five_hour_state == null and .order.five_hour_basis == null
   and .order.five_hour_mismatch == null'
expect "기록: 재부착 부여는 리셋 손실 세 칸이 null 이다" "$out" \
  '.verdict == "GRANT" and .basis == "resume-bound" and .order.reset_loss_bp == null and .order.reset_loss_cands == null
   and .order.reset_loss_rate == null'

# 10. 한도 있음 쪽 증거가 이긴다. 5시간 키가 없고 표본 증거가 한도 없음이어도, 해제 시각이
# 지금보다 뒤인 프레임의 5시간 판독이 있으면 한도 없음이 아니다.
check "우선 원칙: 해제 전 프레임 5시간 판독이 표본 증거를 이긴다" \
  "$(g5 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400)]) | EV(["a"]) | FR5("a"; ($now + 3600))' acct:a)" "known/-"

# 11. 한도 뒤 회수. run.sh 를 부분 셸에서 소싱하고 라우터 질의를 실제 봉투 하나로 바꿔
# `reclaim_has_other_account` 의 종료 코드를 본다. 이 단계의 직전 계정은 z 다.
tr_reclaim_case() {
  # tr_reclaim_case <봉투> — 회수 판정의 종료 코드.
  local d="$WORK/reclaim" rc=0
  mkdir -p "$d"
  printf '{}\n' > "$d/inventory.json"
  printf '%s\n' 1 2 3 z > "$d/S1.window"
  RUN_DIR="$d"
  TR_RC_ENV="$1"
  run_routed() { return 0; }
  route_inventory_check() { return 0; }
  spawn_route_request() { printf '{}'; }
  route_lineage_of() { printf 'S1'; }
  stage_kind_of() { printf 'implement'; }
  resolve_account() { printf '/seat'; }
  route_gather_context() { printf '{}'; }
  route_decide() { cat >/dev/null; printf '%s' "$TR_RC_ENV"; }
  reclaim_has_other_account S1 || rc=$?
  printf '%s' "$rc"
}
UNC='ITEMS([LG("r1"; "S1"; "z"; true)]) | REQ({event: "limit-reclaim"})'
for row in 'Z5("a"; 0.1; 86400)|EV(["a"])|evidence|1' 'N5("a"; 0.1; 86400)|.|absent|0' 'UA("a"; 0.1; 0.1)|EV(["a"])|null|0' \
           'UA("a"; 0.1; 0.1) + {five_hour_limit: {state: "unlimited", source: "auto"}}|.|published|0'; do
  IFS='|' read -r ua ev basis want <<EOF
$row
EOF
  out=$(decide "$UN_JQ ONLY([\"a\",\"z\"]) | USE([$ua, UB(\"z\"; 0; 0)]) | $ev | $UNC")
  expect "회수: 재배정 봉투의 five_hour_basis 가 $basis 이다" "$out" \
    ".verdict == \"GRANT\" and .basis == \"reassigned-after-limit\" and .account == \"a\" and .admitted_as == \"known\"
     and (.order.five_hour_basis | tostring) == \"$basis\""
  check "회수: five_hour_basis $basis 인 부여의 회수 판정은 rc $want" "$(tr_in_run "$TR_RUN_SH" tr_reclaim_case "$out")" "$want"
done

# 12. 5시간 한도 발행 상태. 신선한 사용량 행의 `five_hour_limit.state` 가 limited·unlimited
# 면 형태 추정보다 앞서 그룹 5시간 창을 정하고 근거는 `published` 다. 추정이 내렸을 판정이
# 다르면 그 판정이 `mismatch` 에 남는다. 사례마다 발행 상태를 지운 대조를 둔다.
# 12-1. 발행 limited — 사용률 0 이고 표본 증거가 한도 없음인 그룹도 한도 있음이다.
UPZ='ONLY(["a"]) | USE([Z5("a"; 0.5; 86400) | FL("limited")]) | EV(["a"])'
check "발행 limited: 사용률 0·표본 증거 한도 없음 그룹이 known/published, 어긋남 evidence" "$(g5m "$UPZ" acct:a)" "known/published/evidence"
check "발행 limited 대조: 발행 상태가 없으면 표본 증거로 한도 없음" \
  "$(g5m 'ONLY(["a"]) | USE([Z5("a"; 0.5; 86400)]) | EV(["a"])' acct:a)" "unlimited/evidence/-"
expect "발행 limited: 봉투가 known/published 와 어긋남 evidence 를 싣는다" "$(decide "$UN_JQ $UPZ")" \
  '.verdict == "GRANT" and .order.five_hour_state == "known" and .order.five_hour_basis == "published"
   and .order.five_hour_mismatch == "evidence"'
expect "발행 limited: live 임대의 5시간 합이 여유를 넘으면 입회하지 않는다" \
  "$(admit1 "$UN_JQ ONLY([\"a\"]) | USE([Z5(\"a\"; 0.0; 86400) | FL(\"limited\")]) | EV([\"a\"]) | L3(\"a\")")" \
  '.admitted == false and .failed == ["five_hour"]'
check "발행 limited: 5시간 값이 없는 그룹은 unknown/published, 어긋남 absent" \
  "$(g5m 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400) | FL("limited")])' acct:a)" "unknown/published/absent"
check "발행 limited 대조: 발행 상태가 없으면 unlimited/absent" \
  "$(g5m 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400)])' acct:a)" "unlimited/absent/-"
# 12-2. 발행 unlimited — 관측된 5시간 창과 해제 전 프레임 판독보다 앞선다.
UPU='ONLY(["a"]) | USE([UA("a"; 0.85; 0.0) | FL("unlimited")])'
check "발행 unlimited: 사용률 0.85 그룹이 unlimited/published, 어긋남 limited" "$(g5m "$UPU" acct:a)" "unlimited/published/limited"
check "발행 unlimited 대조: 발행 상태가 없으면 known" "$(g5m 'ONLY(["a"]) | USE([UA("a"; 0.85; 0.0)])' acct:a)" "known/-/-"
expect "발행 unlimited: live 임대의 5시간 합이 넘쳐도 입회한다" "$(admit1 "$UN_JQ $UPU | L3(\"a\")")" \
  '.admitted == true and .failed == []'
expect "발행 unlimited 대조: 발행 상태가 없으면 입회하지 않는다" \
  "$(admit1 "$UN_JQ ONLY([\"a\"]) | USE([UA(\"a\"; 0.85; 0.0)]) | L3(\"a\")")" '.admitted == false'
check "발행 unlimited: live 임대의 5시간 합이 넘쳐도 재검증을 통과한다" "$(un_reval "$UPU | L3(\"a\")" "$RES_JSON")" 0
check "발행 unlimited 대조: 발행 상태가 없으면 재검증이 거절한다" \
  "$(un_reval 'ONLY(["a"]) | USE([UA("a"; 0.85; 0.0)]) | L3("a")' "$RES_JSON")" 1
check "발행 unlimited: 5시간 값이 없는 그룹은 unlimited/published, 어긋남 없음" \
  "$(g5m 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400) | FL("unlimited")])' acct:a)" "unlimited/published/-"
check "발행 unlimited: 해제 전 프레임 5시간 판독이 있어도 한도 없음" \
  "$(g5m 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400) | FL("unlimited")]) | FR5("a"; ($now + 3600))' acct:a)" "unlimited/published/limited"
check "발행 unlimited 대조: 발행 상태가 없으면 프레임 판독이 이긴다" \
  "$(g5m 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400)]) | FR5("a"; ($now + 3600))' acct:a)" "known/-/-"
# 12-3. 그룹 판정 — limited 표가 이기고, unknown·키 없음 행은 표를 던지지 않는다.
check "발행 그룹: limited + unlimited → limited" \
  "$(g5m 'ONLY(["a","b"]) | USE([(N5("a"; 0.5; 86400) + {org_hash: "o"} | FL("limited")), (N5("b"; 0.5; 86400) + {org_hash: "o"} | FL("unlimited"))])' org:o)" \
  "unknown/published/absent"
check "발행 그룹: unlimited + unknown → unlimited" \
  "$(g5m 'ONLY(["a","b"]) | USE([(N5("a"; 0.5; 86400) + {org_hash: "o"} | FL("unlimited")), (UA("b"; 0.3; 0.5) + {org_hash: "o"} | FL("unknown"))])' org:o)" \
  "unlimited/published/limited"
check "발행 그룹 대조: 같은 두 행에 발행 상태가 없으면 한도 있음" \
  "$(g5m 'ONLY(["a","b"]) | USE([N5("a"; 0.5; 86400) + {org_hash: "o"}, UA("b"; 0.3; 0.5) + {org_hash: "o"}])' org:o)" "known/-/-"
check "발행 그룹: unknown + 키 없음 → 형태 추정(absent)" \
  "$(g5m 'ONLY(["a","b"]) | USE([(N5("a"; 0.5; 86400) + {org_hash: "o"} | FL("unknown")), N5("b"; 0.5; 86400) + {org_hash: "o"}])' org:o)" \
  "unlimited/absent/-"
# 12-4. 대체 경로 — 표가 없으면 오늘의 판정 그대로이고 어긋남 칸이 없다.
check "발행 대체: unknown 만 있는 그룹은 표본 증거로 한도 없음" \
  "$(g5m 'ONLY(["a"]) | USE([Z5("a"; 0.5; 86400) | FL("unknown")]) | EV(["a"])' acct:a)" "unlimited/evidence/-"
check "발행 대체: 문자열 five_hour_limit 는 키 없음과 같다" \
  "$(g5m 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400) + {five_hour_limit: "limited"}])' acct:a)" "unlimited/absent/-"
check "발행 대체: 어휘 밖 state 는 키 없음과 같다" \
  "$(g5m 'ONLY(["a"]) | USE([N5("a"; 0.5; 86400) | FL("x")])' acct:a)" "unlimited/absent/-"
check "발행 대체: unknown 만 있는 그룹의 판정은 발행 상태가 없을 때와 바이트가 같다" \
  "$(classify "$UN_JQ ONLY([\"a\"]) | USE([Z5(\"a\"; 0.5; 86400) | FL(\"unknown\")]) | EV([\"a\"])" | jq -c '.groups')" \
  "$(classify "$UN_JQ ONLY([\"a\"]) | USE([Z5(\"a\"; 0.5; 86400)]) | EV([\"a\"])" | jq -c '.groups')"
check "발행 대체: 낡은 사용량 파일의 발행 상태는 읽지 않는다" \
  "$(g5m 'ONLY(["a"]) | USE([UA("a"; 0.1; 0.5) | FL("unlimited")]) | .usage.written_at_epoch = ($now - 100000)' acct:a)" "unknown/-/-"
expect "발행 대체: 봉투의 어긋남 칸은 null 이다" \
  "$(decide "$UN_JQ ONLY([\"a\"]) | USE([N5(\"a\"; 0.5; 86400) | FL(\"unknown\")])")" \
  '.order.five_hour_basis == "absent" and .order.five_hour_mismatch == null'
# 12-5. 부여 기록 줄 — 발행 limited 부여의 줄이 근거와 어긋남을 싣는다.
un_pick() {
  local d="$WORK/unpick"
  rm -rf "$d"; mkdir -p "$d"
  ( . "$TR_ROUTE"; RUN_DIR="$d"; route__affinity_grant '{"run_id":"r1","lineage":"S1","event":"first"}' "$1" "$NOW" ) 2>/dev/null
  cat "$d/route-picks.jsonl" 2>/dev/null
}
check "발행 limited: 부여 기록 줄이 published 와 어긋남 evidence 를 싣는다" \
  "$(un_pick "$(decide "$UN_JQ $UPZ")" | jq -c '[.five_hour_state, .five_hour_basis, .five_hour_mismatch]')" '["known","published","evidence"]'
check "발행 limited 대조: 발행 상태가 없는 부여 기록 줄의 어긋남은 null 이다" \
  "$(un_pick "$(decide "$UN_JQ ONLY([\"a\"]) | USE([Z5(\"a\"; 0.5; 86400)]) | EV([\"a\"])")" \
     | jq -c '[.five_hour_state, .five_hour_basis, .five_hour_mismatch]')" '["unlimited","evidence",null]'
# 12-6. 대여 등록 행 — 발행 unlimited 면 five-hour-cap 과 window-stale 을 받지 않는다.
check "발행 unlimited: 대여 등록 행은 five-hour-cap 을 건너뛴다" \
  "$(ulwhy 'UBLK | CCX(.windows.five_hour.utilization = 0.9 | FL("unlimited")) | ITEMS([LG("r0"; "X#1"; "cc"; true)])')" null
check "발행 unlimited 대조: 발행 상태가 없으면 five-hour-cap" \
  "$(ulwhy 'UBLK | CCX(.windows.five_hour.utilization = 0.9) | ITEMS([LG("r0"; "X#1"; "cc"; true)])')" "five-hour-cap"
check "발행 unlimited: 5시간 창이 낡은 대여 등록 행은 window-stale 이 아니다" \
  "$(ulwhy 'UBLK | CCX(.windows.five_hour.observed_at_epoch = ($now - 100000) | FL("unlimited"))')" null
check "발행 unlimited 대조: 발행 상태가 없으면 낡은 5시간 창의 대여 등록 행은 막힌다" \
  "$(ulwhy 'UBLK | CCX(.windows.five_hour.observed_at_epoch = ($now - 100000))')" "window-stale"

# ===========================================================================
# 질문 가능 스테이지의 주간 여유 기준. 문맥에 `config.ask` 가 있고 요청 종류가 질문
# 가능이면, 재부착까지 버티지 못하는 후보(r7 < (1 + resume_n) × 주간 예약)가 대여 층·
# U 부류 다음 두 자리(`ask-headroom`)에서 뒤로 가고 그 후보에서는 유지가 꺼진다. 수치는
# 주입 예약 TR7 에서 유도한다 — 기준은 3 × TR7, 입회는 주간 사용이 10000 − TR7 이하일
# 때다. 세 계정의 주간 리셋은 하루 뒤라 W7 은 모두 0 이다.
# ===========================================================================
AK_NEED=$((3 * TR7))
AK_FIT_MAX=$((10000 - AK_NEED))
AK_ADM_MAX=$((10000 - TR7))
AK_SHORT=$(((AK_FIT_MAX + AK_ADM_MAX) / 2))
AK_FIT=$((AK_FIT_MAX / 2))
AK_JQ='
def AKON: .config.ask = {resume_n: 2};
def AW($acct): .leases.items += [LR("r2"; "W1"; $acct; "wait"; null; true; 1)];
'
# 실측 재현의 문맥. u7 은 입회되나 버티지 못하고 5시간이 가장 낮다. x·y 는 버틴다.
AKS="ONLY([\"u7\",\"x\",\"y\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT), UB(\"x\"; 3000; $AK_FIT), UB(\"y\"; 4000; $AK_FIT)]) | REQ({kind: \"audit\"})"
AK_NULL='.order.ask_need_bp == null and .order.ask_r7_bp == null and .order.ask_fits == null and .order.ask_avoided == null'
# ak_same <이름> <필터 A> <필터 B> — 두 문맥의 판정 종류·계정·근거·고른 자리가 같다.
ak_same() {
  check "$1" "$(decide "$2" | jq -c '[.verdict, .account, (.basis // .reason), .order.picked_by]')" \
    "$(decide "$3" | jq -c '[.verdict, .account, (.basis // .reason), .order.picked_by]')"
}
check "질문 기준: 주입 수치가 버팀·못 버팀·입회 구간을 가른다" \
  "$([ "$AK_FIT" -le "$AK_FIT_MAX" ] && [ "$AK_FIT_MAX" -lt "$AK_SHORT" ] && [ "$AK_SHORT" -le "$AK_ADM_MAX" ] && printf ok)" ok
DEAD='ITEMS([LG("r1"; "S1"; "u7"; false)]) | REQ({event: "crash-retry"})'
for ph in burst rest; do
  if [ "$ph" = burst ]; then pf='.'; else pf='del(.phase)'; fi
  # 1. 실측 재현.
  expect "질문 기준 $ph 1 대조: 새 기준이 없으면 u7 이다" "$(decide "$AK_JQ $pf | $AKS")" '.account == "u7"'
  expect "질문 기준 $ph 1: 버티지 못하는 u7 을 피한다" "$(decide "$AK_JQ $pf | $AKS | AKON")" \
    ".verdict == \"GRANT\" and .account != \"u7\" and .order.ask_avoided == [\"u7\"] and .order.ask_fits == true
     and .order.ask_need_bp == $AK_NEED"
  # 2. 유지.
  expect "질문 기준 $ph 2 대조: 새 기준이 없으면 유지가 u7 을 잡는다" \
    "$(decide "$AF_JQ $AK_JQ $pf | $AKS | AFON | AFF(\"u7\"; 60)")" '.account == "u7" and .order.picked_by == "affinity"'
  for k in audit reconverge; do
    expect "질문 기준 $ph 2 ($k): 버티지 못하는 직전 계정은 유지하지 않는다" \
      "$(decide "$AF_JQ $AK_JQ $pf | $AKS | AFON | AFF(\"u7\"; 60) | REQ({kind: \"$k\"}) | AKON")" \
      '.account != "u7" and .order.affinity_account == "u7"'
  done
  # 3. 후보 하나.
  expect "질문 기준 $ph 3: 후보가 u7 뿐이면 u7 이다" \
    "$(decide "$AK_JQ $pf | ONLY([\"u7\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT)]) | AKON")" \
    '.verdict == "GRANT" and .account == "u7" and .order.picked_by == "only" and .order.ask_fits == false and .order.ask_avoided == []'
  # 4. 경계.
  expect "질문 기준 $ph 4: r7 이 기준과 같으면 버틴다" \
    "$(decide "$AK_JQ $pf | ONLY([\"u7\"]) | USE([UB(\"u7\"; 1000; $AK_FIT_MAX)]) | AKON")" \
    ".order.ask_r7_bp == $AK_NEED and .order.ask_fits == true"
  expect "질문 기준 $ph 4: r7 이 기준보다 1 작으면 버티지 못한다" \
    "$(decide "$AK_JQ $pf | ONLY([\"u7\"]) | USE([UB(\"u7\"; 1000; $((AK_FIT_MAX + 1)))]) | AKON")" \
    ".order.ask_r7_bp == $((AK_NEED - 1)) and .order.ask_fits == false"
  # 5. 버티는 후보가 없을 때.
  AK5="ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 3000; $((AK_SHORT - 500))), UB(\"x\"; 1000; $AK_SHORT)]) | AFON | AFF(\"x\"; 60)"
  expect "질문 기준 $ph 5 대조: 새 기준이 없으면 유지가 x 를 잡는다" "$(decide "$AF_JQ $AK_JQ $pf | $AK5")" '.account == "x"'
  expect "질문 기준 $ph 5: 모두 버티지 못하면 r7 이 큰 쪽이고 직전 계정도 유지하지 않는다" \
    "$(decide "$AF_JQ $AK_JQ $pf | $AK5 | AKON")" \
    '.account == "u7" and .order.picked_by == "ask-headroom" and .order.ask_fits == false and .order.affinity_account == "x"
     and .order.ask_avoided == ["x"]'
  # 6. 대조.
  ak_same "질문 기준 $ph 6: generic 은 새 기준이 켜져도 오늘과 같다" \
    "$AK_JQ $pf | $AKS | REQ({kind: \"generic\"}) | AKON" "$AK_JQ $pf | $AKS | REQ({kind: \"generic\"})"
  expect "질문 기준 $ph 6: generic 은 네 칸이 null 이다" "$(decide "$AK_JQ $pf | $AKS | REQ({kind: \"generic\"}) | AKON")" \
    ".account == \"u7\" and $AK_NULL"
  expect "질문 기준 $ph 6: config.ask 가 없으면 네 칸이 null 이다" "$(decide "$AK_JQ $pf | $AKS")" "$AK_NULL"
  AK6W="ONLY([\"x\",\"y\"]) | USE([UW(\"x\"; W(0.3; \$now + 3600); W(0.1; \$now + 3600)), UB(\"y\"; 1000; $AK_FIT)])"
  ak_same "질문 기준 $ph 6: 버티는 계정끼리는 W7 이 오늘처럼 정한다" "$AK_JQ $pf | $AK6W | AKON" "$AK_JQ $pf | $AK6W"
  expect "질문 기준 $ph 6: 버티는 계정끼리의 W7 갈래" "$(decide "$AK_JQ $pf | $AK6W | AKON")" '.account == "x" and .order.picked_by == "w7"'
  AK6R="ONLY([\"x\",\"y\"]) | USE([UB(\"x\"; 1000; $((AK_FIT + 500))), UB(\"y\"; 1000; $AK_FIT)])"
  ak_same "질문 기준 $ph 6: 버티는 계정끼리는 주간 키·쉼 층이 오늘처럼 정한다" "$AK_JQ $pf | $AK6R | AKON" "$AK_JQ $pf | $AK6R"
  # 7. 대여 층.
  expect "질문 기준 $ph 7: 버티는 대여 행보다 버티지 못하는 일반 계정이 먼저다" \
    "$(decide "$LJ $AK_JQ $pf | OPEN | USE([UB(\"a\"; 1000; $AK_SHORT), UA(\"cc\"; 0.1; 0.1) + {lending: DEC}]) | AKON")" \
    '.verdict == "GRANT" and .account == "a" and .order.ask_fits == false'
  # 8. 충돌 재시도.
  for ev in crash-retry hollow-retry; do
    D="$DEAD | REQ({event: \"$ev\"})"
    expect "질문 기준 $ph 8 ($ev): 버티지 못하는 자기 계정은 다른 계정으로 옮긴다" \
      "$(decide "$AK_JQ $pf | ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT), UB(\"x\"; 3000; $AK_FIT)]) | $D | AKON")" \
      '.verdict == "GRANT" and .account == "x" and .basis == "reassigned-no-room"'
    expect "질문 기준 $ph 8 ($ev): 버티는 자기 계정은 sticky" \
      "$(decide "$AK_JQ $pf | ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 1000; $AK_FIT), UB(\"x\"; 3000; $AK_FIT)]) | $D | AKON")" \
      ".verdict == \"GRANT\" and .account == \"u7\" and .basis == \"sticky\" and $AK_NULL"
    expect "질문 기준 $ph 8 ($ev): 다른 후보가 없으면 sticky" \
      "$(decide "$AK_JQ $pf | ONLY([\"u7\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT)]) | $D | AKON")" \
      ".verdict == \"GRANT\" and .account == \"u7\" and .basis == \"sticky\" and $AK_NULL"
    expect "질문 기준 $ph 8 ($ev): 종류 없는 옛 FIFO 대기 항목에 막혀도 sticky" \
      "$(decide "$AK_JQ $pf | ONLY([\"u7\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT)]) | $D | AW(\"u7\") | AKON")" \
      ".verdict == \"GRANT\" and .account == \"u7\" and .basis == \"sticky\" and $AK_NULL"
    expect "질문 기준 $ph 8 ($ev): 다른 후보도 못 버티고 자기 계정 r7 이 가장 크면 sticky" \
      "$(decide "$AK_JQ $pf | ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT), UB(\"x\"; 1000; $((AK_SHORT + 500)))]) | $D | AKON")" \
      ".verdict == \"GRANT\" and .account == \"u7\" and .basis == \"sticky\" and $AK_NULL"
    expect "질문 기준 $ph 8 ($ev): 다른 후보의 r7 이 더 크면 그 계정으로 옮긴다" \
      "$(decide "$AK_JQ $pf | ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 1000; $((AK_SHORT + 500))), UB(\"x\"; 1000; $AK_SHORT)]) | $D | AKON")" \
      '.verdict == "GRANT" and .account == "x" and .basis == "reassigned-no-room"'
    AK8="ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT), UB(\"x\"; 3000; $AK_FIT)])"
    for f in "ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 1000; $((AK_ADM_MAX + 1))), UB(\"x\"; 3000; $AK_FIT)]) | $D|입회되지 않는 자기 계정" \
             "$AK8 | $D | .leases.state = \"corrupt\" | .leases.corrupt = [{path: \"/t/x.lease\", key: \"r9+x\", why: \"schema\"}]|임대 표 손상" \
             "$AK8 | $D | .borrow = {state: \"corrupt\"}|차용 기록 손상" \
             "OPEN | PIN | USE([UB(\"a\"; 1000; $AK_SHORT), UA(\"cc\"; 0.1; 0.1) + {lending: DEC}]) | LIVE(\"a\"; false) | REQ({event: \"$ev\"})|고정 계정 불일치"; do
      ak_same "질문 기준 $ph 8 ($ev): ${f##*|} 은 새 기준이 없을 때와 같다" "$LJ $AK_JQ $pf | ${f%|*} | AKON" "$LJ $AK_JQ $pf | ${f%|*}"
      expect "질문 기준 $ph 8 ($ev): ${f##*|} 은 sticky 로 바뀌지 않는다" "$(decide "$LJ $AK_JQ $pf | ${f%|*} | AKON")" '.basis != "sticky"'
    done
  done
  # 10. 범위와 경계.
  for k in design audit split visual implement review lead-fix reconverge; do
    expect "질문 기준 $ph 10(a): $k 에서 새 기준이 켜진다" "$(decide "$AK_JQ $pf | $AKS | REQ({kind: \"$k\"}) | AKON")" \
      '.account != "u7" and .order.ask_avoided == ["u7"]'
  done
  for k in generic shift ''; do
    expect "질문 기준 $ph 10(a): '$k' 에서 새 기준이 꺼진다" "$(decide "$AK_JQ $pf | $AKS | REQ({kind: \"$k\"}) | AKON")" \
      ".account == \"u7\" and $AK_NULL"
  done
  expect "질문 기준 $ph 10(b): 주간 창을 모르는 계정은 버티지 못하고 r7 이 null 이다" \
    "$(decide "$AK_JQ $pf | ONLY([\"u\"]) | USE([UW(\"u\"; W(0.1; \$now + 3600); null)]) | AKON")" \
    '.verdict == "GRANT" and .account == "u" and .order.ask_r7_bp == null and .order.ask_fits == false'
  expect "질문 기준 $ph 10(c): 창을 모르는 U 부류는 버티지 못하는 알려진 계정 뒤다" \
    "$(decide "$AK_JQ $pf | ONLY([\"uu\",\"u7\"]) | USE([UW(\"uu\"; (W(0.1; \$now + 3600) | .observed_at_epoch = (\$now - 7200)); W(0.1; \$now + 86400)), UB(\"u7\"; 1000; $AK_SHORT)]) | AKON")" \
    '.account == "u7" and .order.ask_fits == false'
  AKE="$AKS | .inventory.accounts += [A(\"z\")] | .usage.accounts += [UB(\"z\"; 0; 0)] | ITEMS([LG(\"r1\"; \"S1\"; \"z\"; true)]) | REQ({event: \"limit-reclaim\"})"
  expect "질문 기준 $ph 10(e) 대조: 한도 회수의 새 기준 없는 순서는 u7 이다" "$(decide "$AK_JQ $pf | $AKE")" \
    '.account == "u7" and .basis == "reassigned-after-limit"'
  expect "질문 기준 $ph 10(e): 한도 회수의 직전 계정 제외 경로에서도 새 기준이 순서를 정한다" \
    "$(decide "$AK_JQ $pf | $AKE | AKON")" \
    '.account != "u7" and .account != "z" and .basis == "reassigned-after-limit" and .order.ask_avoided == ["u7"]'
  AKF="ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 1000; $AK_SHORT), UB(\"x\"; 2000; $AK_SHORT)]) | AFON | AFF(\"x\"; 60)"
  expect "질문 기준 $ph 10(f) 대조: 새 기준이 없으면 유지가 x 를 잡는다" "$(decide "$AF_JQ $AK_JQ $pf | $AKF")" \
    '.account == "x" and .order.picked_by == "affinity"'
  expect "질문 기준 $ph 10(f): r7 이 같은 두 못 버티는 후보에서 유지가 직전 계정을 잡지 않는다" \
    "$(decide "$AF_JQ $AK_JQ $pf | $AKF | AKON")" '.account == "u7" and .order.affinity_account == "x" and .order.picked_by == "spread"'
  AKG="ONLY([\"u7\",\"x\"]) | USE([UB(\"u7\"; 3000; $AK_SHORT), UB(\"x\"; 1000; $AK_FIT)])"
  expect "질문 기준 $ph 10(g) 대조: 새 기준이 없어도 x 다" "$(decide "$AK_JQ $pf | $AKG")" '.account == "x"'
  expect "질문 기준 $ph 10(g): 1등이 버티고 2등이 못 버티면 ask-headroom 이고 피한 계정은 없다" \
    "$(decide "$AK_JQ $pf | $AKG | AKON")" '.account == "x" and .order.picked_by == "ask-headroom" and .order.ask_avoided == []'
done
# 10(d). 쉼 정렬의 r7 과 새 기준의 r7 은 같은 값이다. 대여 행에서도 같다.
expect "질문 기준 10(d): 쉼 부여의 r7_bp 와 ask_r7_bp 가 같다" "$(decide "$AK_JQ del(.phase) | $AKS | AKON")" \
  '.order.phase == "rest" and .order.r7_bp != null and .order.r7_bp == .order.ask_r7_bp'
expect "질문 기준 10(d): 대여 행의 쉼 부여에서도 r7_bp 와 ask_r7_bp 가 같다" "$(decide "$LJ $AK_JQ del(.phase) | UBLK | AKON")" \
  '.account == "cc" and .order.r7_bp != null and .order.r7_bp == .order.ask_r7_bp'
# 10(h). 설정 오류는 질문 가능 종류의 요청에서만 난다.
for v in -1 1.5 '"2"'; do
  out=$(ctx "$AK_JQ $AKS | AKON | .config.ask.resume_n = $v" | bash "$TR_ROUTE" decide 2>&1)
  case "$out" in
    *config.ask*) ok "질문 기준 10(h): resume_n $v 는 config.ask 오류로 끝난다" ;;
    *) bad "질문 기준 10(h): resume_n $v 는 config.ask 오류로 끝난다" "$out" ;;
  esac
  ak_same "질문 기준 10(h): resume_n $v 여도 generic 은 오늘과 같다" \
    "$AK_JQ $AKS | REQ({kind: \"generic\"}) | AKON | .config.ask.resume_n = $v" "$AK_JQ $AKS | REQ({kind: \"generic\"})"
done

# ===========================================================================
# 전역 충돌 린트 파생
# ===========================================================================
LT="$WORK/lint"
mk_tree() {
  # mk_tree <dir> <harness 본문> <gate.sh 본문>
  local dir="$1"
  mkdir -p "$dir/scripts" "$dir/plugins/cc-cmds/orchestrator"
  printf '%s\n' '#!/usr/bin/env bash' 'export GATE="$root/gate.sh"' "$2" > "$dir/scripts/test-gate.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'RUN_DIR="$1"' "$3" > "$dir/plugins/cc-cmds/orchestrator/gate.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'LEDGER=""' > "$dir/plugins/cc-cmds/orchestrator/run.sh"
}
lint_case() {
  # lint_case <이름> <dir> <기대 rc> [출력에 있어야 할 문면]
  local rc=0
  ROOT="$2" bash "$TR_LINT" >"$2.out" 2>"$2.err" || rc=$?
  check "린트 $1 → rc $3" "$rc" "$3"
  if [ -n "${4:-}" ]; then
    check "린트 $1 → $4" "$(cat "$2.out" "$2.err" | grep -c -F "$4")" 1
  fi
}
mk_tree "$LT/t1" 'MANIFEST="a"' 'ORCH_DIR=x
. "$ORCH_DIR/sib.sh"'
printf '%s\n' 'MANIFEST=""' > "$LT/t1/plugins/cc-cmds/orchestrator/sib.sh"
lint_case "하네스 이름을 대입하는 형제를 소싱" "$LT/t1" 1 "[충돌] MANIFEST"
rm -f "$LT/t1/plugins/cc-cmds/orchestrator/sib.sh"
lint_case "형제를 지운 같은 트리" "$LT/t1" 0
mk_tree "$LT/t3" 'MANIFEST="a"' 'for g in x; do
  . "$g"
done'
lint_case "비리터럴 소스 줄" "$LT/t3" 2
mk_tree "$LT/t4" 'MANIFEST="a"' 'for g in x; do
  . "$g"  # lint-harness-global-collisions: child-shell
done
. "$ORCH_DIR/sib.sh"  # lint-harness-global-collisions: child-shell'
printf '%s\n' 'MANIFEST=""' > "$LT/t4/plugins/cc-cmds/orchestrator/sib.sh"
lint_case "자식 셸 표지가 붙은 소스 줄" "$LT/t4" 0 "파생 없음"
mk_tree "$LT/arm" 'GUARD_X=1
GUARD_Y=1' 'case "${GUARD_X:-}" in
  0) ;;
  *) readonly GUARD_X=0 ;;
esac
  case "${GUARD_Y:-}" in 0) ;; *) readonly GUARD_Y=0 ;; esac'
lint_case "case 갈래 머리 뒤 readonly 이름 추출" "$LT/arm" 1
check "case 갈래 머리 뒤 이름 둘 다 보고" "$(sed -n 's#^FAIL: \[충돌\] \([^ ]*\) — .*$#\1#p' "$LT/arm.err" | sort | tr '\n' ' ')" "GUARD_X GUARD_Y "
rc=0; bash "$TR_LINT" >"$LT/real.out" 2>&1 || rc=$?
check "실제 트리에서 린트가 초록" "$rc" 0

# ===========================================================================
# 급한 런. 요청의 `urgent: true` 는 대기 순위의 앞자리, 호스트 보류 면제, 그리고 공유 차용
# 중인 기증 그룹의 두 번째 풀을 준다. 레인 고정 요청은 급하지 않은 요청과 같다. 기증 그룹
# h 는 a·c 두 계정이고 차용 기증자는 a 다. 첫 이관 풀의 다른 그룹은 b 하나다. 주간 예약은
# TR7(2400), 5시간 예약은 TR5(3000)이다.
# ===========================================================================
UJ='
def URG: REQ({urgent: true});
def SHR: .borrow.share = true;
def HH($ua; $uc): .inventory.accounts = [A("a"), A("c")]
  | USE([UB("a"; 1000; $ua) + {org_hash: "h"}, UB("c"; 1000; $uc) + {org_hash: "h"}]);
def HB($ua; $uc): .inventory.accounts = [A("a"), A("b"), A("c")]
  | USE([UB("a"; 1000; $ua) + {org_hash: "h"}, UB("b"; 1000; 1000), UB("c"; 1000; $uc) + {org_hash: "h"}]);
def UW1($run; $lin; $acct; $seq; $k; $u): LR($run; $lin; $acct; "wait"; null; true; $seq) + {stage_kind: $k}
  + (if $u then {urgent: true} else {} end);
def UGR: LR("r1"; "S1"; "a"; "grant"; RES; true; 1) + {stage_kind: "implement", urgent_donor: true};
'
# uwhy <필터> <계정> — 급한 요청의 기증 그룹 술어가 계정에 내는 첫 원인(null 이면 통과).
uwhy() { un_jq "$UJ $1" "rt_cost_apply | rt_prep(\$schema) as \$p | rt_urgent_donor_why(\$p; rt_av(\$p; \"$2\")) | tostring" | tr -d '"'; }
# uhold <필터> — 기증 그룹 부여의 급한 유지가 계정 a 에 내는 답.
uhold() { un_jq "$UJ $1" 'rt_cost_apply | rt_prep($schema) as $p | rt_urgent_hold_ok($p; rt_av($p; "a"))'; }
UBASE='HH(2000; 2000) | LEND("a") | SHR | URG'
check "기증 그룹 술어: 공유 차용 중 급한 요청에 기증자 a 는 통과" "$(uwhy "$UBASE" a)" null
check "기증 그룹 술어: 그룹 동료 c 도 통과" "$(uwhy "$UBASE" c)" null
check "기증 그룹 술어: 급하지 않은 요청은 not-urgent" "$(uwhy 'HH(2000; 2000) | LEND("a") | SHR' a)" not-urgent
check "기증 그룹 술어: 공유가 없으면 no-share" "$(uwhy 'HH(2000; 2000) | LEND("a") | URG' a)" no-share
for st in intent returning; do
  check "기증 그룹 술어: $st 기록의 공유는 no-share" \
    "$(uwhy "HH(2000; 2000) | .borrow = BRW(\"$st\"; \"a\"; \"/h/.claude-a\") | SHR | URG" a)" no-share
done
check "기증 그룹 술어: 다른 그룹 계정은 not-donor" "$(uwhy 'HB(2000; 2000) | LEND("a") | SHR | URG' b)" not-donor
check "기증 그룹 술어: draining 계정은 unattended-off" \
  "$(uwhy "$UBASE | .inventory.accounts[0].unattended = \"draining\"" a)" unattended-off
check "기증 그룹 술어: 로그인이 끊긴 계정은 logged-out" "$(uwhy "$UBASE | .usage.accounts[0].login = \"expired\"" a)" logged-out
check "기증 그룹 술어: 디렉터리 불일치 계정은 mismatch" "$(uwhy "$UBASE | .usage.accounts[0].config_dir = \"/elsewhere\"" a)" mismatch
check "기증 그룹 술어: 사용량이 신선하지 않으면 usage-stale" "$(uwhy "$UBASE | .usage.written_at_epoch = (\$now - 7200)" a)" usage-stale
check "기증 그룹 술어: 그룹 창이 소진이면 window" "$(uwhy 'HH(2000; 10000) | LEND("a") | SHR | URG' a)" window
check "기증 그룹 술어: 주간 6600 + 예약 2400 은 주간 선 9000 안" "$(uwhy 'HH(2000; 6600) | LEND("a") | SHR | URG' a)" null
check "기증 그룹 술어: 주간 6601 + 예약 2400 은 seven-day-line" "$(uwhy 'HH(2000; 6601) | LEND("a") | SHR | URG' a)" seven-day-line
check "기증 그룹 술어: 5시간 2000 + 예약 3000 은 5시간 선 5000 안" \
  "$(uwhy "$UBASE | .usage.accounts[0].windows.five_hour.utilization = 0.2" a)" null
check "기증 그룹 술어: 5시간 2001 + 예약 3000 은 five-hour-line" \
  "$(uwhy "$UBASE | .usage.accounts[0].windows.five_hour.utilization = 0.2001" a)" five-hour-line
check "기증 그룹 술어: 5시간 창이 판정에 참여하지 않으면 5시간 선을 보지 않는다" \
  "$(uwhy 'HH(2000; 2000) | USE([N5("a"; 0.2; 86400) + {org_hash: "h"}, N5("c"; 0.2; 86400) + {org_hash: "h"}]) | LEND("a") | SHR | URG' a)" null
check "급함: 레인 고정 요청은 급하지 않다" \
  "$(un_jq "$UJ $UBASE | .seat.lane = \"u3\"" 'rt_cost_apply | rt_prep($schema) as $p | [rt_urgent($p), $p.pin != null]')" '[false,true]'

# 급한 유지. 주간 경보선 9500, 5시간 경보선 9000 에서 멈추고, 5시간 창이 판정에 참여하지
# 않으면 5시간 경보선을 보지 않는다.
check "급한 유지: 주간 9499 는 유지" "$(uhold 'HH(1000; 9499) | LEND("a") | SHR | URG')" true
check "급한 유지: 주간 9500 은 유지하지 않는다" "$(uhold 'HH(1000; 9500) | LEND("a") | SHR | URG')" false
check "급한 유지: 5시간 8999 는 유지" "$(uhold "$UBASE | .usage.accounts[0].windows.five_hour.utilization = 0.8999")" true
check "급한 유지: 5시간 9000 은 유지하지 않는다" "$(uhold "$UBASE | .usage.accounts[0].windows.five_hour.utilization = 0.9")" false
check "급한 유지: 5시간 창이 판정에 참여하지 않으면 주간만 본다" \
  "$(uhold 'USE([N5("a"; 0.9; 86400) + {org_hash: "h"}, N5("c"; 0.9; 86400) + {org_hash: "h"}]) | .inventory.accounts = [A("a"), A("c")] | LEND("a") | SHR | URG')" true
check "급한 유지: 공유가 끊기면 유지하지 않는다" "$(uhold 'HH(1000; 2000) | LEND("a") | URG')" false

# 대기 순위.
check "대기 순위: 급한 항목은 [0, seq], 아닌 항목은 [1, seq]" \
  "$(un_jq "$UJ ." '[rt_wait_rank({urgent: true, seq: 5}), rt_wait_rank({seq: 3}), rt_wait_rank({urgent: "yes", seq: 2})]')" '[[0,5],[1,3],[1,2]]'
check "요청 순위: 급한 새 요청은 [0, infinite], 급하지 않은 새 요청은 null" \
  "$(un_jq "$UJ ." '[rt_req_rank({c: {request: {urgent: true}}, pin: null, own: null}) == [0, infinite],
                     rt_req_rank({c: {request: {}}, pin: null, own: null})]')" '[true,null]'
check "요청 순위: 살아 있는 자기 대기 항목의 seq 에 급함 자리를 얹는다" \
  "$(un_jq "$UJ ." '[{kind: "wait", live: true, seq: 4}] as [$w]
     | [rt_req_rank({c: {request: {urgent: true}}, pin: null, own: $w}),
        rt_req_rank({c: {request: {}}, pin: null, own: ($w + {urgent: true})}),
        rt_req_rank({c: {request: {}}, pin: null, own: $w}),
        rt_req_rank({c: {request: {urgent: true}}, pin: "u3", own: null})]')" '[[0,4],[0,4],[1,4],null]'
check "대기 순위: 급한 새 요청은 급한 대기자 뒤, 급하지 않은 대기자 앞" \
  "$(un_jq "$UJ ." '[([0, 3] < [0, infinite]), ([0, infinite] < [1, 1])]')" '[true,true]'

# 급하지 않은 요청과 급한 요청의 봉투. 급함이 바꾸는 것은 `urgent: true` 하나다.
check "급하지 않은 봉투는 urgent 키를 싣지 않는다" "$(decide '.' | jq -c 'has("urgent")')" false
check "갈래가 같으면 급한 봉투는 urgent 하나만 더한다" "$(decide 'REQ({urgent: true})' | jq -c 'del(.urgent)')" "$(decide '.')"
check "고정 요청의 봉투는 urgent 를 싣지 않는다" \
  "$(decide 'REQ({urgent: true}) | .seat.lane = "u3"' | jq -c 'has("urgent")')" false
check "급하지 않은 요청에는 공유 표시가 바이트를 바꾸지 않는다" \
  "$(decide "$UJ HH(2000; 2000) | LEND(\"a\") | SHR")" "$(decide "$UJ HH(2000; 2000) | LEND(\"a\")")"

# 두 번째 풀. 첫 풀이 비면 급한 요청은 기증 그룹에서 받는다.
out=$(decide "$UJ $UBASE")
expect "두 번째 풀: 공유 차용 중 급한 요청은 기증 그룹에서 GRANT urgent_donor" "$out" \
  '.verdict == "GRANT" and .urgent_donor == true and .urgent == true and (.account == "a" or .account == "c")
   and .txn.op == "write" and .txn.record.urgent_donor == true'
seen "$out"
out=$(decide "$UJ HH(2000; 2000) | LEND(\"a\") | URG")
expect "두 번째 풀: 공유가 없으면 기증 그룹을 쓰지 않는다" "$out" '.verdict != "GRANT"'
check "두 번째 풀이 비면 첫 풀의 후보 없음 판정에 urgent 만 더한다" "$(printf '%s' "$out" | jq -c 'del(.urgent)')" \
  "$(decide "$UJ HH(2000; 2000) | LEND(\"a\")")"
expect "두 번째 풀: intent 기록의 공유는 기증 그룹을 내주지 않는다" \
  "$(decide "$UJ HH(2000; 2000) | .borrow = BRW(\"intent\"; \"a\"; \"/h/.claude-a\") | SHR | URG")" '(.urgent_donor // false) == false'
expect "두 번째 풀: 주간 선을 넘는 기증 그룹은 쓰지 않는다" "$(decide "$UJ HH(2000; 6601) | LEND(\"a\") | SHR | URG")" \
  '.verdict != "GRANT"'
expect "두 번째 풀: 첫 풀에 후보가 있으면 첫 풀이 먼저다" "$(decide "$UJ HB(2000; 2000) | LEND(\"a\") | SHR | URG")" \
  '.verdict == "GRANT" and .account == "b" and (.urgent_donor // false) == false'
URC='REQ({event: "limit-reclaim", bound_account: "a"})'
out=$(decide "$UJ $UBASE | $URC")
expect "두 번째 풀: 한도 뒤 재배정은 직전 기증자를 뺀다" "$out" \
  '.verdict == "GRANT" and .account == "c" and .urgent_donor == true'

# 급한 FIFO. 앞선 항목은 후보 그룹의 앞선 대기 항목과 어느 그룹이든 급한 앞선 대기 항목이다.
# 주간 4500 이면 자기 몫 2400 은 담아도 급한 앞선 대기자 몫까지는 주간 선 9000 을 넘는다.
out=$(decide "$UJ HH(2000; 4500) | LEND(\"a\") | SHR | URG")
expect "급한 FIFO: 앞선 대기자가 없으면 주간 4500 에서 GRANT" "$out" '.verdict == "GRANT" and .urgent_donor == true'
out=$(decide "$UJ HH(2000; 4500) | LEND(\"a\") | SHR | URG | ITEMS([UW1(\"r2\"; \"S7\"; \"z\"; 1; \"implement\"; true)])")
expect "급한 FIFO: 다른 그룹의 급한 앞선 대기자 몫을 못 담으면 그룹 없는 fifo-yield" "$out" \
  '.verdict == "WAIT" and .reason == "fifo-yield" and .group == null and .urgent == true'
expect "급한 FIFO: 다른 그룹의 급하지 않은 대기자는 세지 않는다" \
  "$(decide "$UJ HH(2000; 4500) | LEND(\"a\") | SHR | URG | ITEMS([UW1(\"r2\"; \"S7\"; \"z\"; 1; \"implement\"; false)])")" \
  '.verdict == "GRANT" and .urgent_donor == true'
expect "급한 FIFO: 자기 항목보다 뒤의 급한 대기자는 세지 않는다" \
  "$(decide "$UJ HH(2000; 4500) | LEND(\"a\") | SHR | URG | ITEMS([UW1(\"r1\"; \"S1\"; \"a\"; 1; \"implement\"; false), UW1(\"r2\"; \"S7\"; \"z\"; 2; \"implement\"; true)])")" \
  '.verdict == "GRANT" and .urgent_donor == true'
expect "급한 FIFO: 종류 없는 급한 앞선 대기자가 있으면 fifo-yield" \
  "$(decide "$UJ $UBASE | ITEMS([LR(\"r2\"; \"S7\"; \"z\"; \"wait\"; null; true; 1) + {urgent: true}])")" \
  '.verdict == "WAIT" and .reason == "fifo-yield" and .group == null'
expect "급한 대기: 급하지 않은 앞선 대기자를 앞지른다" \
  "$(decide "$KW $FIFO | USE([UA(\"a\"; 0.5; 0.1)]) | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"implement\")]) | REQ({urgent: true})")" \
  '.verdict == "GRANT" and .account == "a" and .urgent == true'
expect "급한 대기: 급한 앞선 대기자는 앞지르지 못한다" \
  "$(decide "$KW $FIFO | USE([UA(\"a\"; 0.5; 0.1)]) | ITEMS([WK(\"r2\"; \"S7\"; \"a\"; true; 1; \"implement\") + {urgent: true}]) | REQ({urgent: true})")" \
  '.verdict == "WAIT" and .reason == "fifo-yield" and .urgent == true'

# 호스트 보류 면제.
expect "호스트 보류: 급한 요청은 보류하지 않는다" "$(decide "$HS | $HL | REQ({urgent: true})")" \
  '.verdict == "GRANT" and .reason != "host-saturated" and .urgent == true'

# 살아 있는 급한 기증 그룹 부여의 재개. 유지에서 떨어지면 첫 이관 풀로 옮기고, 받을 곳이
# 없으면 묶인 계정을 실은 그룹 없는 대기다.
out=$(decide "$UJ HH(1000; 3000) | LEND(\"a\") | SHR | URG | ITEMS([UGR]) | REQ({event: \"resume\"})")
expect "급한 재개: 유지 안이면 묶인 계정을 잇는다" "$out" '.verdict == "GRANT" and .account == "a" and .basis == "resume-bound"'
out=$(decide "$UJ HB(1000; 9500) | LEND(\"a\") | SHR | URG | ITEMS([UGR]) | REQ({event: \"resume\"})")
expect "급한 재개: 경보선에서 멈추면 첫 이관 풀로 옮긴다" "$out" \
  '.verdict == "GRANT" and .account == "b" and .basis == "resume-migrated" and .migrated.from == "a"'
out=$(decide "$UJ HH(1000; 9500) | LEND(\"a\") | SHR | URG | ITEMS([UGR]) | REQ({event: \"resume\"})")
expect "급한 재개: 옮길 곳이 없으면 묶인 계정을 실은 그룹 없는 resume-bound-no-room" "$out" \
  '.verdict == "WAIT" and .reason == "resume-bound-no-room" and .group == null and .account == "a" and .until_epoch == null'
out=$(decide "$UJ HH(1000; 10000) | LEND(\"a\") | SHR | URG | ITEMS([UGR]) | REQ({event: \"resume\"})")
expect "급한 재개: 소진이면 그룹 없는 resume-bound-exhausted" "$out" \
  '.verdict == "WAIT" and .reason == "resume-bound-exhausted" and .group == null and .account == "a"'
out=$(decide "$UJ HH(1000; 9500) | LEND(\"a\") | URG | ITEMS([UGR]) | REQ({event: \"resume\"})")
expect "급한 재개: 차용이 끝나 공유가 없으면 유지 탈락으로 옮길 곳을 찾는다" "$out" \
  '.verdict == "WAIT" and .group == null and .account == "a"'
out=$(decide "$UJ HH(1000; 9500) | ITEMS([UGR]) | REQ({event: \"resume\"})")
expect "급한 재개: 차용이 끝난 부여는 오늘의 유지 규칙 그대로다" "$out" '.verdict == "GRANT" and .account == "a"'

# 재검사. 새로 놓는 급한 기증 그룹 부여는 잠금 아래 σ 와 그 기록의 예약으로 두 선을 다시 본다.
urev() {
  un_jq "$UJ $1 | .fresh_nonce = \"n-x\"" \
    "rt_cost_apply | rt_revalidate(\$schema; {run_id: \"r1\", lineage: \"S1\", account: \"a\", nonce: \"$2\", urgent_donor: true,
      reservation_bp: {five_hour: 3000, seven_day: 2400}})"
}
check "재검사: 주간 6600 + 2400 은 통과" "$(urev 'HH(1000; 6600) | LEND("a") | SHR' n-x)" true
check "재검사: 주간 6601 + 2400 은 거절" "$(urev 'HH(1000; 6601) | LEND("a") | SHR' n-x)" false
check "재검사: 소진 창은 거절" "$(urev 'HH(1000; 10000) | LEND("a") | SHR' n-x)" false
check "재검사: 미상 창은 거절" \
  "$(urev 'HH(1000; 2000) | .usage.accounts |= map(.windows.five_hour.observed_at_epoch = ($now - 7200)) | LEND("a") | SHR' n-x)" false
check "재검사: 이어 가는 쓰기는 일반 창 검사다" "$(urev 'HH(1000; 6601) | LEND("a") | SHR' n-old)" true

# 거래 실패. 급한 기증 그룹 부여 기록은 그룹 없는 lease-contention 이다.
check "거래 실패: 급한 기증 그룹 기록은 그룹 없는 대기" \
  "$(un_jq "$UJ HH(1000; 2000) | URG" 'rt_txn_fallback("lease-contention"; {account: "a", urgent_donor: true}) | [.verdict, .group, .reason, .urgent]')" \
  '["WAIT",null,"lease-contention",true]'
check "거래 실패: 급하지 않은 기록은 그 계정의 그룹을 지명" \
  "$(un_jq "$UJ HH(1000; 2000)" 'rt_txn_fallback("lease-contention"; {account: "a"}) | [.verdict, .group, .reason, has("urgent")]')" \
  '["WAIT","org:h","lease-contention",false]'

# 대기 항목의 급함. 열 인자 꼴과 거짓 열한째 인자는 바이트가 같고, 같은 키에 다시 넣으면
# seq 를 지킨다.
check "대기 항목: 열 인자 꼴은 급함 거짓과 바이트가 같다" \
  "$(un_jq "$UJ ." '[rt_wait_record({items: []}; "r1"; "S1"; "a"; "/h"; "n"; 1; []; $schema; "implement"),
                     rt_wait_record({items: []}; "r1"; "S1"; "a"; "/h"; "n"; 1; []; $schema; "implement"; false)] | (.[0] == .[1]) and (.[0] | has("urgent") | not)')" true
du=$(tnew urgwaits)
uput() { bash "$TR_ROUTE" lease-wait-put --table "$du" --now "$NOW" --run-id r1 --lineage "$1" --account a --config-dir /h/.claude-a --holder "$TR_HOLDER" "${@:2}"; }
# 보유자가 일찍 죽으면 lease-wait-put 은 빈 출력을 내므로, 그 회귀를 이 이름으로 먼저 드러낸다.
check "lease-wait-put 단언 앞: 보유자 TR_HOLDER 가 살아 있다" \
  "$( . "$TR_ORCH/liveness.sh"; TZ=UTC0 cc_proc_fingerprint "$TR_HOLDER" )" "$TR_HOLDER_FP"
u0=$(uput U0 --kind implement)
expect "lease-wait-put --urgent 없이는 urgent 키가 없다" "$u0" '(has("urgent") | not) and .seq == 1'
u1=$(uput U1 --kind implement --urgent 1)
expect "lease-wait-put --urgent 1 은 urgent: true" "$u1" '.urgent == true and .seq == 2'
expect "lease-wait-put --urgent 의 다른 값은 싣지 않는다" "$(uput U2 --urgent yes)" '(has("urgent") | not) and .seq == 3'
expect "같은 키에 급함 없이 다시 넣으면 seq 를 지키고 급함은 빠진다" "$(uput U1 --kind implement)" '.seq == 2 and (has("urgent") | not)'
expect "같은 키에 급함으로 다시 넣으면 seq 를 지킨다" "$(uput U0 --kind implement --urgent 1)" '.seq == 1 and .urgent == true'

# ===========================================================================
# 모음 전역 검사
# ===========================================================================
if [ "$TR_REAL_PACE_EXISTED" = "0" ]; then
  check "실제 HOME 의 pace 디렉터리가 생기지 않았다" "$([ -e "$TR_REAL_PACE" ] && printf 있음 || printf 없음)" "없음"
fi
if [ "$TR_REAL_LEASES_EXISTED" = "0" ]; then
  check "실제 HOME 에 임대 표가 생기지 않았다" "$([ -e "$TR_REAL_PACE/leases" ] && printf 있음 || printf 없음)" "없음"
fi

# 부류 포괄: 봉투의 모든 판정 토큰이 어느 사례에서든 관측됐는가. 목록은 봉투
# 계약의 어휘이고, 각 토큰이 route.sh 에 실제로 철자돼 있는지도 함께 본다.
for tok in \
  "PARK inventory-corrupt" "PARK no-enabled-account" "PARK lease-table-corrupt" "PARK own-lease-corrupt" \
  "PARK resume-unbound" "PARK resume-logged-out" "PARK resume-bound-ineligible" "PARK resume-bound-unknown-account" \
  "PARK deadline" "PARK borrow-record-corrupt" "PARK lent-seat-unrouted" \
  "PARK pinned-publish-blocked" "PARK pinned-lend-blocked" "PARK pinned-lane-ineligible" \
  "PARK pinned-publish-no-successor" \
  "WAIT group-exhausted" "WAIT no-room" "WAIT unknown-concurrency" "WAIT resume-bound-exhausted" \
  "WAIT resume-bound-no-room" "WAIT resume-bound-borrowed" "WAIT pinned-borrowed" "WAIT lease-lock-busy" "WAIT lease-contention" "WAIT fifo-yield" \
  "GRANT first" "GRANT sticky" "GRANT resume-bound" "GRANT reassigned-after-limit" "GRANT reassigned-no-room" \
  "GRANT after-wait" "GRANT shift-seat-fallback" "GRANT single-seat" "GRANT resume-migrated"; do
  if grep -F -x "$tok" "$SEEN" >/dev/null; then ok "부류 포괄: $tok 관측"; else bad "부류 포괄: $tok 관측" "어느 사례에서도 나오지 않았다"; fi
  if grep -F "\"${tok#* }\"" "$TR_ROUTE" >/dev/null; then :; else bad "부류 포괄: ${tok#* } 가 route.sh 에 없다"; fi
done

# TK1 분류 완전성: `event=resume` 의 판정이 낼 수 있는 PARK 이유는 모두 게이트 운반 act 의
# 두 부류 중 하나에 든다 — 새 요청으로 넘어가는 다섯(게이트의 닫힌 목록)이거나, 오늘처럼
# park 하는 런 전체·설정 이유다. 이유는 판정 앞단(`rt_resume` 를 부르기 전까지의
# `rt_decide`)과 `rt_resume` 본문에서 철자로 뽑고, 이름 붙은 PARK 생성기는 그 이유로
# 읽는다. 라우터에 새 이유가 생기면 어느 부류에도 없어 여기서 먼저 빨개진다.
tk1_fall=$(sed -n '/^gate_launch_route_carry() {/,/^}/s/^ *\(deadline|resume-[a-z|-]*\)) bcls=fall ;;$/\1/p' "$TR_ORCH/gate.sh" \
  | tr '|' '\n' | LC_ALL=C sort | tr '\n' ' ')
check "TK1: 게이트의 넘어가는 이유 목록이 다섯이다" "$tk1_fall" \
  "deadline resume-bound-ineligible resume-bound-unknown-account resume-logged-out resume-unbound "
tk1_stay="lease-table-corrupt borrow-record-corrupt lent-seat-unrouted inventory-corrupt own-lease-corrupt pinned-publish-blocked pinned-lend-blocked pinned-publish-no-successor pinned-lane-ineligible"
tk1_src=$( { sed -n '/^def rt_decide(/,/rt_resume(\$p)$/p' "$TR_ROUTE"; sed -n '/^def rt_resume(/,/^def rt_lend_block(/p' "$TR_ROUTE"; } )
tk1_seen=$( { printf '%s\n' "$tk1_src" | grep -oE 'rt_park\("[a-z-]+"' | sed 's/^rt_park("//; s/"$//'
              case "$tk1_src" in (*'rt_park_deadline('*) printf 'deadline\n' ;; esac
              case "$tk1_src" in (*rt_park_borrow_corrupt*) printf 'borrow-record-corrupt\n' ;; esac
              case "$tk1_src" in (*rt_park_unrouted*) printf 'lent-seat-unrouted\n' ;; esac
              case "$tk1_src" in (*rt_park_publish*) printf 'pinned-publish-blocked\n' ;; esac
              case "$tk1_src" in (*rt_park_lend*) printf 'pinned-lend-blocked\n' ;; esac
              # 이관 선택은 후보가 없을 때 이름 붙은 생성기 `rt_park_no_successor` 로 PARK 한다.
              case "$tk1_src" in (*rt_park_no_successor*|*rt_mig_pick*|*rt_mig_admit*) printf 'pinned-publish-no-successor\n' ;; esac
              # 이관 고정의 보통 입장은 정책 검사에 걸리면 `rt_park_mig_policy` 로 PARK 한다.
              case "$tk1_src" in (*rt_park_mig_policy*|*rt_mig_admit*) printf 'pinned-lane-ineligible\n' ;; esac; } | LC_ALL=C sort -u)
check "TK1: 판정 앞단과 rt_resume 에서 뽑은 PARK 이유가 열네 개다 (공허하지 않다)" "$(printf '%s\n' "$tk1_seen" | grep -c .)" "14"
check "TK1: rt_resume 이 이관 고정의 보통 입장을 부른다" "$(case "$tk1_src" in (*'rt_mig_admit($p; "resume-bound"; $fr)'*) printf 예 ;; (*) printf 아니오 ;; esac)" "예"
tk1_miss=""
for tk1_r in $tk1_seen; do
  case " $tk1_fall $tk1_stay " in *" $tk1_r "*) ;; *) tk1_miss="$tk1_miss $tk1_r" ;; esac
done
check "TK1: event=resume 의 모든 PARK 이유가 두 부류 중 하나에 든다" "${tk1_miss:-없음}" "없음"
tk1_both=""
for tk1_r in $tk1_stay; do
  case " $tk1_fall " in *" $tk1_r "*) tk1_both="$tk1_both $tk1_r" ;; esac
done
check "TK1: 두 부류는 겹치지 않는다" "${tk1_both:-없음}" "없음"

passed=$(count_results PASS)
failed=$(count_results FAIL)
assertions=$((passed + failed))
if [ "$assertions" -lt "$ASSERTION_FLOOR" ]; then
  bad "단언 하한" "실행된 단언 $assertions 개가 하한 $ASSERTION_FLOOR 미만이다 — 사례 순회가 무너졌다"
  failed=$((failed + 1))
fi
printf 'test-route: %d passed, %d failed, %d assertions\n' "$passed" "$failed" "$assertions"
[ "$failed" -eq 0 ]
