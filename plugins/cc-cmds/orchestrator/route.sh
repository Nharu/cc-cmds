#!/usr/bin/env bash
# route.sh — 스테이지를 어느 계정의 설정 디렉터리로 띄울지 정하는 라우터.
#
# 세 층으로 나뉜다.
#
#   순수 코어    표준 입력의 문맥 JSON 하나를 읽어 표준 출력에 답을 낸다. 시계도
#                환경도 파일도 읽지 않는다 — `now` 까지 문맥 필드다. 분수가 드는
#                연산은 전부 여기서 jq 로 하고, 척도는 정수 베이시스 포인트(bp)
#                하나다. bash 3.2 에는 정수 산술만 있고, 부동소수 비교는 이
#                라우터가 판정하는 바로 그 경계에서 틀린다.
#   수집·임대    인벤토리 스냅숏, 사용량 파일, 이 런의 스테이지 로그, 기기 임대 표를
#                읽어 문맥을 모으고, 락 아래에서만 임대 파일을 쓴다.
#   진입         `route_resolve` — 휴면 가드를 보고 휴면 봉투나 활성 경로를 낸다.
#
# 최상위에는 함수 정의와 가드 붙은 `readonly` 상수뿐이다. 게이트는 호출마다
# `run.sh` 를 통해 이 파일을 소싱하므로 최상위 명령은 모든 게이트 진입의 비용이
# 되고, 이음매 시험은 소싱 전후의 스칼라 변수를 비교하면서 `readonly` 인 이름만
# 면제한다. 그래서 `$(…)` 도 `mkdir` 도 trap 도 최상위에 두지 않고, 파일의
# 디렉터리는 필요할 때 `route__dir` 로 구한다. 이름은 대입이 `ROUTE_`, 함수가
# `route_`(내부는 `route__`) 접두다 — 전역 충돌 린트는 하네스와 게이트 사이만 보고
# 게이트 쪽 파일끼리나 함수 이름끼리의 충돌은 보지 않는다.
#
# 드라이버는 스테이지를 띄울 때마다 `route_resolve` 를 부른다. 인벤토리 기준선을
# 받아 런의 라우팅 기록(`run.sh` 의 `run_routed`)이 1 인 런은 여기서 계정을 고르고,
# 기록이 없는 런과 이 파일만 소싱한 셸은 휴면 답을 받는다.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`, no `wait -n`.

# ---------------------------------------------------------------------------
# 출하 상수. 정규 값이면 두고 아니면 덮어쓰는 가드 모양이라 두 번 소싱돼도
# `readonly` 재선언으로 죽지 않고, 호출자가 다른 값을 미리 심을 수도 없다.
# 시험은 이 값들을 단언하지 않고 문맥으로 주입한다.
# ---------------------------------------------------------------------------
case "${ROUTE_K_SEVEN_DAY:-}" in
  2) ;;
  *) readonly ROUTE_K_SEVEN_DAY=2 ;;
esac
case "${ROUTE_K_FIVE_HOUR:-}" in
  1) ;;
  *) readonly ROUTE_K_FIVE_HOUR=1 ;;
esac
case "${ROUTE_K_SHIFT:-}" in
  1) ;;
  *) readonly ROUTE_K_SHIFT=1 ;;
esac
case "${ROUTE_C_FIVE_HOUR:-}" in
  0.15) ;;
  *) readonly ROUTE_C_FIVE_HOUR=0.15 ;;
esac
case "${ROUTE_C_SEVEN_DAY:-}" in
  0.02) ;;
  *) readonly ROUTE_C_SEVEN_DAY=0.02 ;;
esac
# 실측 비용 표. 칸의 표본은 끝난 지 `MAX_AGE_S` 안인 것 중 최신 `MAX_N` 개이고,
# `MIN_N` 개 미만이면 칸을 만들지 않는다. 대표값 아래로는 창별 바닥값을 쓴다 —
# 사용률이 0.01 단위로 와서 그냥 중앙값은 0 이 되고, 비용 0 은 입장을 무제한으로
# 연다. 위생 문턱은 창 하나의 표본이 중앙값에 들어갈 조건이다.
case "${ROUTE_COST_MAX_AGE_S:-}" in
  604800) ;;
  *) readonly ROUTE_COST_MAX_AGE_S=604800 ;;
esac
case "${ROUTE_COST_MAX_N:-}" in
  40) ;;
  *) readonly ROUTE_COST_MAX_N=40 ;;
esac
case "${ROUTE_COST_MIN_N:-}" in
  3) ;;
  *) readonly ROUTE_COST_MIN_N=3 ;;
esac
case "${ROUTE_COST_FLOOR_FIVE_HOUR:-}" in
  0.01) ;;
  *) readonly ROUTE_COST_FLOOR_FIVE_HOUR=0.01 ;;
esac
case "${ROUTE_COST_FLOOR_SEVEN_DAY:-}" in
  0.005) ;;
  *) readonly ROUTE_COST_FLOOR_SEVEN_DAY=0.005 ;;
esac
case "${ROUTE_COST_HYG_MIN_FRAMES:-}" in
  3) ;;
  *) readonly ROUTE_COST_HYG_MIN_FRAMES=3 ;;
esac
case "${ROUTE_COST_HYG_MIN_COVER:-}" in
  0.5) ;;
  *) readonly ROUTE_COST_HYG_MIN_COVER=0.5 ;;
esac
# 표본 저장소의 보존과 판독 상한. 문맥에 싣지 않는다 — 앞의 둘은 작성기 프로세스가,
# 뒤의 하나는 수집 쪽 셸이 그대로 쓴다.
case "${ROUTE_COST_KEEP_S:-}" in
  1209600) ;;
  *) readonly ROUTE_COST_KEEP_S=1209600 ;;
esac
case "${ROUTE_COST_KEEP_LINES:-}" in
  4000) ;;
  *) readonly ROUTE_COST_KEEP_LINES=4000 ;;
esac
case "${ROUTE_COST_READ_MAX_BYTES:-}" in
  8388608) ;;
  *) readonly ROUTE_COST_READ_MAX_BYTES=8388608 ;;
esac
# 출처별 TTL. 스테이지 로그·트래커·사용량 주소 세 출처가 같은 값이지만 이름을
# 공유하지 않는다 — 한쪽을 고칠 때 다른 쪽이 따라 움직이면 안 된다.
case "${ROUTE_TTL_STAGE_LOG_S:-}" in
  1800) ;;
  *) readonly ROUTE_TTL_STAGE_LOG_S=1800 ;;
esac
# 트래커 출처는 cc-lane 의 옛 발행기가 내는 창이다. 새 발행기가 설치되기 전까지
# 그 창을 읽어야 계정이 모름으로 떨어지지 않으므로 남겨 둔다.
case "${ROUTE_TTL_TRACKER_S:-}" in
  1800) ;;
  *) readonly ROUTE_TTL_TRACKER_S=1800 ;;
esac
# 사용량 주소 출처(`oauth-usage`)는 cc-lane 발행 에이전트가 계정마다 OAuth 사용량
# 주소를 직접 불러 얻은 창이다.
case "${ROUTE_TTL_OAUTH_USAGE_S:-}" in
  1800) ;;
  *) readonly ROUTE_TTL_OAUTH_USAGE_S=1800 ;;
esac
case "${ROUTE_FILE_STALE_FACTOR:-}" in
  3) ;;
  *) readonly ROUTE_FILE_STALE_FACTOR=3 ;;
esac
case "${ROUTE_LEASE_LOCK_WAIT_S:-}" in
  5) ;;
  *) readonly ROUTE_LEASE_LOCK_WAIT_S=5 ;;
esac
# 보유 전용 잠금 대기 예산. `lease-hold` 는 인자로 받을 때만 이 값을 쓰고, 인자가
# 없으면 입장과 같은 `ROUTE_LEASE_LOCK_WAIT_S` 다. 이 값을 넘기는 호출처는 떨어져
# 나간 감독자의 자기 보유 하나다 — 보유는 입장 합계를 바꾸지 않는 쓰기라 오래
# 기다려도 공정성을 해치지 않지만, 다른 호출처의 최악 대기를 늘리지 않으려고 기본값으로
# 두지 않는다.
case "${ROUTE_LEASE_HOLD_WAIT_S:-}" in
  30) ;;
  *) readonly ROUTE_LEASE_HOLD_WAIT_S=30 ;;
esac
case "${ROUTE_LEASE_LOCK_ORPHAN_S:-}" in
  60) ;;
  *) readonly ROUTE_LEASE_LOCK_ORPHAN_S=60 ;;
esac
case "${ROUTE_LEASE_SCHEMA:-}" in
  'cc-cmds-lease v1') ;;
  *) readonly ROUTE_LEASE_SCHEMA='cc-cmds-lease v1' ;;
esac
# 멈춘 스테이지의 보호 기록. 게이트 감독자가 쓰고 지우며, cc-lane 의 차용 기증자
# 선택이 읽는다. 본문 규칙은 `route__halt_hold_put_main` 의 머리 주석이 정한다.
case "${ROUTE_HALT_HOLD_SCHEMA:-}" in
  'cc-cmds-hold v1') ;;
  *) readonly ROUTE_HALT_HOLD_SCHEMA='cc-cmds-hold v1' ;;
esac
# 런의 시각 발행 고정 기록. 게이트가 쓰고 cc-lane 의 차용 기증자 선택이 읽는다. 본문
# 규칙은 `route__visual_pin_put_main` 의 머리 주석이 정한다.
case "${ROUTE_VISUAL_PIN_SCHEMA:-}" in
  'cc-cmds-visual-pin v1') ;;
  *) readonly ROUTE_VISUAL_PIN_SCHEMA='cc-cmds-visual-pin v1' ;;
esac
case "${ROUTE_INVENTORY_SCHEMA:-}" in
  'cc-lane-accounts v1') ;;
  *) readonly ROUTE_INVENTORY_SCHEMA='cc-lane-accounts v1' ;;
esac
case "${ROUTE_USAGE_SCHEMA:-}" in
  'cc-lane-usage v1') ;;
  *) readonly ROUTE_USAGE_SCHEMA='cc-lane-usage v1' ;;
esac
case "${ROUTE_BORROW_SCHEMA:-}" in
  'cc-lane-borrow v1') ;;
  *) readonly ROUTE_BORROW_SCHEMA='cc-lane-borrow v1' ;;
esac
# 운용 단계 기록. cc-lane 이 쓰고 라우터는 읽기만 한다. 쉼의 문턱은 비용 표본에서
# 모은 주간/5시간 비율로 세는데, 두 창을 다 통과한 표본의 5시간 증가량 합이 최소
# 질량보다 작으면 출하 기본 비율로 대신한다.
case "${ROUTE_PHASE_SCHEMA:-}" in
  'cc-lane-phase v1') ;;
  *) readonly ROUTE_PHASE_SCHEMA='cc-lane-phase v1' ;;
esac
case "${ROUTE_REST_MIN_MASS:-}" in
  2.0) ;;
  *) readonly ROUTE_REST_MIN_MASS=2.0 ;;
esac
case "${ROUTE_COST_SCHEMA:-}" in
  'cc-cmds-cost-sample v1') ;;
  *) readonly ROUTE_COST_SCHEMA='cc-cmds-cost-sample v1' ;;
esac
# 관측 로그. 거래가 GRANT·WAIT 봉투를 낼 때마다 한 줄을 남긴다. 크기 문턱을 넘으면
# 스키마가 다르거나 깨진 줄과 보존 나이를 넘은 줄을 지우고, 그래도 넘으면 최신 줄부터
# 문턱 안에 드는 만큼 남긴다. 시험은 소싱 전에 같은 이름을 작은 값으로 미리 정한다.
case "${ROUTE_OBSERVE_SCHEMA:-}" in
  'cc-cmds-route-observe v1') ;;
  *) readonly ROUTE_OBSERVE_SCHEMA='cc-cmds-route-observe v1' ;;
esac
case "${ROUTE_OBSERVE_MAX_BYTES:-}" in
  16777216) ;;
  *) readonly ROUTE_OBSERVE_MAX_BYTES=16777216 ;;
esac
case "${ROUTE_OBSERVE_KEEP_S:-}" in
  10368000) ;;
  *) readonly ROUTE_OBSERVE_KEEP_S=10368000 ;;
esac
# 런의 직전 계정 기록과 부여 기록. 런 디렉터리의 `route-affinity` 는 그 런이 마지막으로
# 받은 계정 하나이고, 같은 런의 live 임대에 있거나 단계가 끝난 지 TTL 안이면 유효하다.
# 유지 문턱은 5시간 상한의 백분율이다 — 상한에 비례해야 상한을 바꿔도 뜻이 남는다.
# `route-picks.jsonl` 은 부여마다 고른 근거 한 줄이고 덧붙이기만 한다.
case "${ROUTE_AFFINITY_SCHEMA:-}" in
  'cc-cmds-route-affinity v1') ;;
  *) readonly ROUTE_AFFINITY_SCHEMA='cc-cmds-route-affinity v1' ;;
esac
case "${ROUTE_PICK_SCHEMA:-}" in
  'cc-cmds-route-pick v1') ;;
  *) readonly ROUTE_PICK_SCHEMA='cc-cmds-route-pick v1' ;;
esac
case "${ROUTE_AFFINITY_TTL_S:-}" in
  3600) ;;
  *) readonly ROUTE_AFFINITY_TTL_S=3600 ;;
esac
case "${ROUTE_AFFINITY_HOLD_PCT:-}" in
  50) ;;
  *) readonly ROUTE_AFFINITY_HOLD_PCT=50 ;;
esac
# 질문으로 멈출 수 있는 스테이지의 새 세션은 멈춘 뒤 같은 계정의 재부착까지 주간 여유가
# 버티는 계정에 먼저 앉는다. 버틴다는 것은 후보의 주간 여유 r7 이 `(1 + n) × 이번 요청의
# 주간 예약` 이상이라는 뜻이고, n 이 이 상수다 — 이번 구간, 재부착이 다시 요구하는 예약,
# 멈춘 동안 다른 런이 쓰는 몫. 질문 가능 종류는 jq 의 `rt_ask_kinds` 가 닫는다. 문맥에
# `config.ask` 가 없으면 기준은 꺼진다. 가드된 상수라 운용 중에 기준을 끄거나 n 을 바꾸는
# 길은 이 값을 바꾸는 patch 릴리스뿐이다.
case "${ROUTE_ASK_RESUME_N:-}" in
  2) ;;
  *) readonly ROUTE_ASK_RESUME_N=2 ;;
esac

route__dir() { cd "$(dirname "${BASH_SOURCE[0]}")" && pwd; }

route__warn() {
  # `run.sh` 의 `warn` 이 있으면 그것을 쓴다 — 드라이버의 표준 오류는 한 모양이어야
  # 아침 감사가 한 문법으로 읽는다. route.sh 만 소싱한 셸에는 없다.
  if declare -F warn >/dev/null 2>&1; then
    warn "$@"
  else
    printf '[route][warn] %s\n' "$*" >&2
  fi
}

# ---------------------------------------------------------------------------
# 시험 교차 지점. 제품에서는 아무것도 하지 않는다. 시험은 이 파일을 소싱한 래퍼
# 프로세스에서 이 함수들을 재정의한 뒤 `route__main` 을 불러 순서를 고정한다.
# 환경 변수로 여는 시험 갈래는 두지 않는다 — 환경은 스테이지가 게이트에 닿는
# 통로라 그대로 위조 통로가 된다.
# ---------------------------------------------------------------------------
route__hook_locked() { :; }
route__hook_listed() { :; }
route__hook_decided() { :; }
route__hook_written() { :; }
route__hook_revalidate() { :; }

# ---------------------------------------------------------------------------
# 순수 코어의 jq 라이브러리. 함수 본문이 내보내는 문자열이라 최상위 전역을 만들지
# 않는다. 이 본문의 어느 줄도 `.` 나 `source` 뒤 공백으로 시작하지 않는다 — 전역
# 충돌 린트가 그런 줄을 소스 줄로 읽는다.
# ---------------------------------------------------------------------------
route__jq_lib() {
  # 표본 스키마는 위의 가드가 문자 그대로 고정한 값이라 따옴표 안에 그대로 넣는다.
  # 판독기가 판정 경로 안에 있어 인자로 넘기면 모든 호출자가 같은 인자를 날라야 한다.
  printf 'def rt_cost_schema: "%s";\n' "$ROUTE_COST_SCHEMA"
  # 주석만 있는 줄은 내보내지 않는다. 호출자는 이 문자열을 jq 의 인자 하나로 넘기고,
  # 리눅스는 인자 하나를 128KiB 로 자르므로(MAX_ARG_STRLEN) 이 라이브러리에 정의를
  # 덧붙이는 호출자(fleet.sh)가 주석까지 실으면 그 상한을 넘어 jq 가 뜨지 못한다.
  # 이 본문에는 역슬래시로 끝나는 주석 줄도, `#` 로 시작하는 줄을 품은 문자열도 없다.
  sed -E '/^[[:space:]]*#/d' <<'JQ'
def rt_wins: ["five_hour", "seven_day"];
def rt_bp: (. * 10000 | round);
# 최근 주간 속도를 재는 창(초). 사용 이력 판독기와 `rt_rate7` 이 함께 읽는다.
def rt_hist_win: 21600;
# 사용 이력 원문 줄(입력)에서 계정마다 창 밖에서 가장 늦게 관측된 주간 줄 하나. 깨진 줄과
# 스키마·형이 틀린 줄은 건너뛴다.
def rt_history_of_lines($now):
  ($now - rt_hist_win) as $t
  | reduce (inputs | fromjson?
            | select((type == "object") and .schema == "cc-lane-usage-history v1"
                     and ((.account | type) == "string") and ((.seven_day | type) == "object")
                     and ((.seven_day.u | type) == "number") and ((.seven_day.resets_at | type) == "number")
                     and ((.seven_day.observed_at | type) == "number") and (.seven_day.observed_at <= $t))) as $l
      ({}; if (.[$l.account].observed_at // -1) < $l.seven_day.observed_at
           then .[$l.account] = {org_hash: $l.org_hash, u: $l.seven_day.u,
                                 resets_at: $l.seven_day.resets_at, observed_at: $l.seven_day.observed_at}
           else . end);
def rt_isint: type == "number" and (. == floor);
def rt_hex2: [(. / 16 | floor), (. % 16)] | map(. as $d | "0123456789ABCDEF" | .[$d:($d + 1)]) | add;
def rt_enc: explode | map(if . >= 65 and . <= 90 then "%" + rt_hex2 else ([.] | implode | @uri) end) | join("");
def rt_key($run; $lin): ($run | rt_enc) + "+" + ($lin | rt_enc);

def rt_lease_why($key; $schema):
  if type != "object" then "not-object"
  elif .schema != $schema then "schema"
  elif ((.kind | type) != "string") or .kind == "" then "kind"
  elif ((.run_id | type) != "string") or .run_id == "" or ((.lineage | type) != "string") or .lineage == "" then "key-fields"
  elif rt_key(.run_id; .lineage) != $key then "key-mismatch"
  elif ((.nonce | type) != "string") or .nonce == "" then "nonce"
  elif (.seq | rt_isint | not) then "seq"
  elif ((.account | type) != "string") or .account == "" or ((.config_dir | type) != "string") then "account"
  elif ((.holders | type) != "array") or (.holders | length) == 0
       or any(.holders[]; (type != "object") or ((.pid | rt_isint) | not) or ((.fp | type) != "string") or .fp == "") then "holders"
  elif (.reservation_bp != null)
       and (((.reservation_bp | type) != "object") or ((.reservation_bp.five_hour | rt_isint) | not) or ((.reservation_bp.seven_day | rt_isint) | not)) then "reservation"
  elif .kind == "grant"
       and ((.reservation_bp == null) or ((.basis | type) != "string") or ((.admitted_as == "known" or .admitted_as == "unknown") | not) or ((.observed | type) != "string")) then "grant-fields"
  else null end;

def rt_parse_table($raw; $names; $schema):
  reduce $names[] as $n ({items: [], corrupt: [], unparsed: []};
    ($n | sub("^.*/"; "") | sub("[.]lease$"; "")) as $key
    | if ($raw[$n] | type) != "array" then .unparsed += [$n]
      else ($raw[$n] | join("\n")) as $text
        | (if ($text | test("^[[:space:]]*$")) then null else (try {v: ($text | fromjson)} catch null) end) as $w
        | if $w == null then .unparsed += [$n]
          else ($w.v | rt_lease_why($key; $schema)) as $why
            | if $why == null then .items += [$w.v + {path: $n}]
              else .corrupt += [{path: $n, key: $key, why: $why}] end
          end
      end);

def rt_table_final($parsed; $stale; $bad; $live):
  ($live | split("\n") | map(select(. != "") | tonumber)) as $l
  | ($parsed.items | to_entries | map(.key as $i | .value + {live: any($l[]; . == $i)})) as $items
  | ($parsed.corrupt
     + ($bad | split("\n") | map(select(. != "") | {path: ., key: (sub("^.*/"; "") | sub("[.]lease$"; "")), why: "unparseable"}))) as $corrupt
  | {state: (if ($corrupt | length) > 0 then "corrupt" else "valid" end),
     items: $items, corrupt: $corrupt,
     stale_corrupt: ($stale | split("\n") | map(select(. != "")))};

def rt_inventory_why($schema; $pfx):
  if length != 1 then "documents"
  else first(.[])
    | if type != "object" then "not-object"
      elif .schema != $schema then "schema"
      elif (.accounts | type) != "array" then "accounts"
      elif any(.accounts[]; type != "object") then "account-not-object"
      elif any(.accounts[]; ((.id | type) != "string") or .id == "") then "id"
      elif ([.accounts[].id] | length) != ([.accounts[].id] | unique | length) then "id-duplicate"
      elif any(.accounts[]; (.config_dir | type) != "string") then "config_dir"
      elif any(.accounts[]; .config_dir | test("[[:cntrl:]]")) then "config_dir-control"
      elif any(.accounts[]; (.config_dir | startswith($pfx)) | not) then "config_dir-prefix"
      elif any(.accounts[]; .config_dir | endswith("/")) then "config_dir-trailing-slash"
      elif ([.accounts[].config_dir] | length) != ([.accounts[].config_dir] | unique | length) then "config_dir-duplicate"
      elif any(.accounts[]; (.unattended == "enabled" or .unattended == "draining" or .unattended == "disabled") | not) then "unattended"
      elif any(.accounts[]; (.interactive_reserved | type) != "boolean") then "interactive_reserved"
      elif any(.accounts[]; .interactive_reserved == true and .unattended != "disabled") then "reserved-not-disabled"
      else "ok" end
  end;

# 대여 등록 키와 발행 전용 키의 연성 판정. 치명 판정과 따로 돌고 인벤토리의 유효성을 바꾸지
# 않는다 — 결함 있는 행은 대여 등록 아님·발행 전용 아님으로 읽힐 뿐이다. 토큰 넷을 cc-lane 과
# 같은 순서로 보고 첫 결함 하나를 낸다. 문서 모양이 치명 판정의 몫이면 `ok` 다.
def rt_lending_why:
  if length != 1 then "ok"
  else first(.[])
    | if type != "object" or ((.accounts | type) != "array") or any(.accounts[]; type != "object") then "ok"
      elif any(.accounts[]; has("interactive_lending") and ((.interactive_lending == "auto" or .interactive_lending == "off") | not))
        then "interactive-lending"
      elif any(.accounts[]; .interactive_lending == "auto" and .interactive_reserved != true) then "lending-not-reserved"
      elif any(.accounts[]; has("publish_only") and ((.publish_only | type) != "boolean")) then "publish-only"
      elif any(.accounts[]; .publish_only == true
               and (.interactive_reserved == true or .unattended != "disabled" or .interactive_lending == "auto"))
        then "publish-not-isolated"
      else "ok" end
  end;
# 인벤토리 행 하나의 대여 등록. 예약이면서 무인 꺼짐인 행에 `auto` 일 때만이다.
def rt_enrolled: .interactive_lending == "auto" and .interactive_reserved == true and .unattended == "disabled";
# 인벤토리 행 하나의 발행 전용. 키가 불리언 참이고, 예약이 아니고, 무인 꺼짐이고, 대여 `auto`
# 가 아닐 때만이다. 같은 계정의 두 번째 설정 디렉터리일 수도, 별개 계정의 디렉터리일 수도
# 있고, 어느 쪽이든 고정된 발행 스테이지만 이 행에 든다.
def rt_publish_row: .publish_only == true and .interactive_reserved != true and .unattended == "disabled"
  and .interactive_lending != "auto";
# 발행 예비분 상한(bp). 발행 전용 행의 그룹 7일 창 실효 사용량이 이보다 작아야 새로 입장한다.
def rt_publish_cap_bp: 9800;

def rt_usage_read($now; $factor; $schema):
  if length != 1 then {state: "corrupt"}
  else first(.[])
    | if type != "object" or .schema != $schema or ((.accounts | type) != "array") then {state: "corrupt"}
      else (((.written_at_epoch | type) == "number") and ((.publish_interval_s | type) == "number")
            and (($now - .written_at_epoch) <= ($factor * .publish_interval_s))) as $fresh
        | {state: "valid", written_at_epoch, publish_interval_s, fresh: $fresh,
           accounts: [.accounts[] | select(type == "object") | if $fresh then . else del(.windows, .lending) end]}
      end
  end;

def rt_borrowing: (.state == "intent") or (.state == "borrowed") or (.state == "returning");
def rt_borrow_read($schema):
  if length != 1 then {state: "corrupt"}
  else first(.[])
    | if type != "object" or .schema != $schema then {state: "corrupt"}
      elif .state == "none" then {state: "none"}
      elif (rt_borrowing | not) then {state: "corrupt"}
      elif ((.lane_config_dir | type) != "string") or .lane_config_dir == ""
           or ((.donor | type) != "object")
           or ((.donor.id | type) != "string") or .donor.id == ""
           or ((.donor.config_dir | type) != "string") or .donor.config_dir == "" then {state: "corrupt"}
      else {state: .state, lane_config_dir: .lane_config_dir, donor: {id: .donor.id, config_dir: .donor.config_dir}}
        # 공유 차용 표시. 상태가 `borrowed` 이고 최상위 `share` 가 불리언 참일 때만 싣는다 —
        # 그 밖의 출력은 바이트가 그대로이고, `share` 의 형이 틀려도 손상이 아니다.
        + (if .state == "borrowed" and .share == true then {share: true} else {} end) end
  end;
def rt_borrow_mark($cfg; $b):
  if ($b | type) != "object" then {}
  elif ($b | rt_borrowing) and ($cfg == $b.lane_config_dir) then {borrow: {state: $b.state, donor: ($b.donor.id? // null)}}
  elif $b.state == "corrupt" then {borrow: {state: "corrupt", donor: null}}
  else {} end;

# 운용 단계 기록의 정규형. 입력은 `-s` 로 읽은 문서 배열이다. 유효 조건은 스키마,
# 다섯 키의 존재와 형(`phase` 문자열, `set_at_epoch` 정수, `until_epoch` 정수나 null,
# `burst_length_s` 정수)뿐이고 모르는 키는 손상이 아니다. 단계 값, burst 와 기한의 짝,
# 기한 상한, 길이 범위는 `rt_phase` 가 본다.
def rt_phase_nil($s): {state: $s, phase: null, until_epoch: null, burst_length_s: null};
def rt_phase_norm($schema):
  if length != 1 then rt_phase_nil("corrupt")
  else first(.[])
    | if type != "object" or .schema != $schema
         or ((["schema", "phase", "set_at_epoch", "until_epoch", "burst_length_s"] - keys) != [])
         or ((.phase | type) != "string") or (.set_at_epoch | rt_isint | not)
         or (((.until_epoch == null) or (.until_epoch | rt_isint)) | not) or (.burst_length_s | rt_isint | not)
      then rt_phase_nil("corrupt")
      else {state: "valid", phase, until_epoch, burst_length_s} end
  end;

# 운용 단계와 그 출처. `$c.now` 하나로 첫 일치가 이긴다. 읽을 수 없는 상태는 모두
# 쉼이다. 몰아 쓰기 시간은 따로 본다 — 60..86400 정수가 아니면 28800 과 `default`
# 이고, 단계는 나머지 필드로 그대로 정한다.
def rt_phase($c):
  (if ($c.phase | type) == "object" then $c.phase else rt_phase_nil("absent") end) as $x
  | ($x.state == "valid") as $v
  | (if $v and ($x.burst_length_s | rt_isint) and $x.burst_length_s >= 60 and $x.burst_length_s <= 86400
     then {burst_length_s: $x.burst_length_s, burst_length_source: "declared"}
     else {burst_length_s: 28800, burst_length_source: "default"} end) as $len
  | (if $x.state == "absent" then {phase: "rest", phase_source: "absent"}
     elif ($v | not) then {phase: "rest", phase_source: "corrupt"}
     elif $x.phase == "burst" and (($x.until_epoch | rt_isint | not) or $x.until_epoch > ($c.now + 86400 + 300))
       then {phase: "rest", phase_source: "corrupt"}
     elif $x.phase == "burst" and $c.now < $x.until_epoch then {phase: "burst", phase_source: "declared"}
     elif $x.phase == "burst" then {phase: "rest", phase_source: "expired"}
     elif $x.phase == "rest" then {phase: "rest", phase_source: "declared"}
     else {phase: "rest", phase_source: "corrupt"} end)
  + {until_epoch: (if $v then $x.until_epoch else null end)} + $len;

def rt_frames_of_file:
  reduce (inputs | (fromjson? // null)) as $f ({ts: null, five_hour: null, seven_day: null};
    if ($f | type) != "object" then .
    else
      (if $f.type == "rate_limit_event" and .ts != null then
         ($f.rate_limit_info.unifiedWindows? // null) as $uw
         | reduce rt_wins[] as $w (.;
             if ($uw | type) == "object" and ($uw[$w] | type) == "object" and ($uw[$w].utilization | type) == "number"
             then .[$w] = {u: $uw[$w].utilization, resets_at: $uw[$w].resetsAt, observed_at_epoch: .ts}
             else . end)
       else . end)
      | if ($f.timestamp | type) == "string" then
          ($f.timestamp | sub("[.][0-9]+"; "") | try fromdateiso8601 catch null) as $e
          | if $e != null then .ts = $e else . end
        else . end
    end)
  | {five_hour, seven_day};

# 비용 표본의 닫힌 부류와 계정 판정. 계정 판정은 원장의 `run_ledger_account_ok` 를 jq
# 술어로 옮긴 것이고 작성기와 판독기가 함께 쓴다.
def rt_cost_kinds: ["design", "audit", "split", "implement", "review", "reconverge"];
def rt_cost_acct_ok: (type == "string") and test("^[A-Za-z0-9._:#+-]{1,64}$") and . != "-" and . != "(미상)";

# 로그 한 번을 지나며 창별 첫·끝 판독을 모은다. `rt_frames_of_file` 은 창마다 마지막
# 프레임만 남기므로 따로 둔다. 프레임 관측 시각은 같은 규칙(바로 앞의 타임스탬프
# 줄)이고, 사용률과 리셋 시각이 둘 다 숫자인 프레임만 센다.
def rt_cost_of_log:
  reduce (inputs | (fromjson? // null)) as $f ({first: null, last: null, dur: null, usd: null, cli: null, w: {five_hour: null, seven_day: null}};
    if ($f | type) != "object" then .
    else
      (if $f.type == "rate_limit_event" and .last != null then
         ($f.rate_limit_info.unifiedWindows? // null) as $uw
         | .last as $t
         | reduce rt_wins[] as $w (.;
             if ($uw | type) == "object" and ($uw[$w] | type) == "object"
                and ($uw[$w].utilization | type) == "number" and ($uw[$w].resetsAt | type) == "number"
             then $uw[$w].utilization as $u | $uw[$w].resetsAt as $r
               | .w[$w] = (if .w[$w] == null then {u0: $u, u1: $u, r0: $r, r1: $r, n: 1, t0: $t, t1: $t}
                           else .w[$w] + {u1: $u, r1: $r, n: (.w[$w].n + 1), t1: $t} end)
             else . end)
       else . end)
      | (if $f.type == "result" and ($f.duration_ms | type) == "number" then
           .dur = $f.duration_ms | .usd = (if ($f.total_cost_usd | type) == "number" then $f.total_cost_usd else null end)
         else . end)
      | (if $f.type == "system" and $f.subtype == "init" and .cli == null and ($f.claude_code_version | type) == "string"
         then .cli = $f.claude_code_version else . end)
      | if ($f.timestamp | type) == "string" then
          ($f.timestamp | sub("[.][0-9]+"; "") | try fromdateiso8601 catch null) as $e
          | if $e != null then .last = $e | .first = (.first // $e) else . end
        else . end
    end);

# 모은 판독에서 표본 한 줄. 끝은 마지막 타임스탬프, 시작은 끝에서 `duration_ms` 를 뺀
# 값이되 첫 타임스탬프보다 이르면 첫 타임스탬프다. 타임스탬프나 결과 줄이 없으면
# 구간을 정할 수 없으므로 null — 결과 줄이 없는 로그는 정상 종료에 닿지 않은 시도다.
def rt_cost_line($run; $lin; $log; $kind; $acct; $schema):
  if .last == null or .first == null or .dur == null then null
  else
    {schema: $schema, run_id: $run, lineage: $lin, log: $log, kind: $kind, account: $acct,
     t_start: ([(.last - (.dur / 1000)), .first] | max), t_end: .last, duration_ms: .dur, usd: .usd, cli: .cli,
     windows: (.w | with_entries(select(.value != null)))}
  end;

# 저장소 정리. 입력은 기존 파일의 날 줄들이다. 파싱되지 않거나 스키마가 다른 줄을
# 버리고, 같은 키(런·로그 이름)의 줄을 새 줄로 바꾸고, `t_end` 가 보존 기간보다
# 오래된 줄을 지운 뒤 `t_end` 기준 최신 `$keep_n` 줄을 남긴다.
def rt_cost_store($new; $now; $keep_s; $keep_n; $schema):
  [inputs | (fromjson? // null) | select(type == "object" and .schema == $schema)
   | select((.run_id != $new.run_id) or (.log != $new.log))]
  + [$new]
  | map(select((.t_end | type) == "number" and .t_end >= ($now - $keep_s)))
  | sort_by(.t_end) | .[-$keep_n:] | .[];

def rt_uaccts($c):
  if ($c.usage.state // "") == "valid"
  then [($c.usage.accounts // [])[] | select(type == "object" and ((.id | type) == "string"))]
  else [] end;
def rt_fresh($c):
  ($c.usage // {}) as $u
  | ($u.state == "valid") and (($u.written_at_epoch | type) == "number") and (($u.publish_interval_s | type) == "number")
    and (($c.now - $u.written_at_epoch) <= ($c.config.file_stale_factor * $u.publish_interval_s));
def rt_orgs($c):
  reduce rt_uaccts($c)[] as $a ({};
    if (($a.org_hash | type) == "string") and $a.org_hash != "" then .[$a.id] = $a.org_hash else . end);
def rt_group_of($orgs; $id): if ($orgs[$id] | type) == "string" then "org:" + $orgs[$id] else "acct:" + $id end;

def rt_cands($c; $orgs; $fresh; $g; $w):
  [rt_uaccts($c)[] | select(rt_group_of($orgs; .id) == $g) | (.windows[$w]? // null)
    | select($fresh and (type == "object") and ((.utilization | type) == "number") and ((.observed_at_epoch | type) == "number"))
    | {u: .utilization, resets_at: .resets_at_epoch, observed: .observed_at_epoch, source: .source}]
  + [($c.frames // [])[] | select((.account | type) == "string") | select(rt_group_of($orgs; .account) == $g)
    | .observed_at_epoch as $t | (.windows[$w]? // null)
    | select((type == "object") and ((.u | type) == "number") and (($t | type) == "number"))
    | {u: .u, resets_at: .resets_at, observed: $t, source: "stage-log"}];

def rt_wstate($c):
  if . == null then {state: "unknown", u_bp: null, resets_at: null, observed: null, source: null}
  elif ((.resets_at | type) == "number") and ($c.now >= .resets_at) then
    {state: "reset_elapsed", u_bp: 0, resets_at: .resets_at, observed: .observed, source: .source}
  elif ((($c.config.ttl_s[(.source // "") | tostring]) | type) != "number")
       or (($c.now - .observed) > $c.config.ttl_s[(.source // "") | tostring]) then
    {state: "unknown", u_bp: null, resets_at: .resets_at, observed: .observed, source: .source}
  else (.u | rt_bp) as $b
    | {state: (if $b >= 10000 then "exhausted" else "known" end), u_bp: $b, resets_at: .resets_at, observed: .observed, source: .source}
  end;

def rt_counted: (.kind == "grant") or (.kind == "wait") or ((.reservation_bp | type) == "object");
def rt_items($c):
  [($c.leases.items // [])[] | select(.live == true)
    | select(((.run_id == $c.request.run_id) and (.lineage == $c.request.lineage)) | not)
    | select(rt_counted)];

# 그룹의 보유 리셋권. 신선한 사용량 파일의 것만 센다 — 낡은 파일에서 정규화기는 창만
# 지우고 `reset_passes` 는 남기며, 스테이지 로그 창은 신선도와 무관하게 합쳐진다.
# 구성 계정 어느 쪽 것을 눌러도 공유 카운터가 채워지므로 id 로 합친다. 형이 틀린
# 기록은 빈 목록이다 — 이 정의는 fleet 도 부르는 `rt_prep` 안에서 돈다.
def rt_gpasses($c; $orgs; $fresh; $g):
  if $fresh | not then []
  else [rt_uaccts($c)[] | select(rt_group_of($orgs; .id) == $g) | .id as $id
         | (if ((.reset_passes | type) == "object") and ((.reset_passes.held | type) == "array") then .reset_passes.held[] else empty end)
         | select(type == "object")
         | select(((.id | type) == "string") and ((.kind | type) == "string")
                  and ((.expires_at_epoch | type) == "number") and (.expires_at_epoch > $c.now))
         | . + {account: $id}]
       | unique_by(.id) | sort_by([.expires_at_epoch, .id]) end;

# 5시간 한도 없음의 형태 추정. 그룹의 발행 판정(`rt_pub5`)이 있으면 이 추정은 판정이
# 되지 않고 `rt_five_win` 이 어긋남 칸의 비교값으로만 쓴다 — 판정은 발행 판정이 없을
# 때만 이 결과다. 주간 창이 알려져 있을 때(known·reset_elapsed)만 5시간 창을 상태
# `unlimited` 로 바꾼다. 사용률이 0 보다 크게 관측된 창은 그대로다. 5시간 창이 unknown
# 이면 신선한 사용량 파일에 그 그룹의 주간 창 행이 있고, 그룹의 어느 사용량 행에도
# 5시간 값이 없으며(키 부재 또는 null — 그 밖의 값은 형이 깨진 창이다), 스테이지 로그
# 프레임에도 그 그룹의 5시간 판독이 없을 때 `basis: "absent"` 다. 사용률 0 이거나 리셋이
# 지난 창은 프레임에 해제 시각이 아직 오지 않은 5시간 판독이 없고 표본 증거 `$ev` 가
# 한도 없음일 때 `basis: "evidence"` 다. 한도 있음 쪽 흔적이 하나라도 있으면 그대로 둔다.
def rt_unl_win($c; $orgs; $fresh; $g; $W; $ev):
  $W.five_hour as $x5 | $W.seven_day as $x7
  | [($c.frames // [])[] | select((.account | type) == "string") | select(rt_group_of($orgs; .account) == $g)
     | (.windows.five_hour? // null) | select(type == "object")] as $f5
  | if ($x7.state != "known") and ($x7.state != "reset_elapsed") then $W
    elif $x5.state == "unknown" then
      [rt_uaccts($c)[] | select(rt_group_of($orgs; .id) == $g)] as $rows
      | if $fresh and (($f5 | length) == 0)
           and any($rows[]; ((.windows | type) == "object") and ((.windows.seven_day | type) == "object"))
           and all($rows[]; ((.windows | type) != "object") or ((.windows | has("five_hour") | not) or (.windows.five_hour == null)))
        then $W + {five_hour: {state: "unlimited", u_bp: 0, resets_at: null, observed: $x7.observed, source: $x7.source, basis: "absent"}}
        else $W end
    elif (($x5.state == "known") and ($x5.u_bp == 0)) or ($x5.state == "reset_elapsed") then
      if any($f5[]; ((.resets_at | type) == "number") and (.resets_at > $c.now)) then $W
      elif ($ev[$g]? // null) == "unlimited" then
        $W + {five_hour: {state: "unlimited", u_bp: 0, resets_at: null, observed: $x5.observed, source: $x5.source, basis: "evidence"}}
      else $W end
    else $W end;

# 그룹의 5시간 한도 발행 판정. 신선한 사용량 파일에서 그룹의 계정 행마다
# `five_hour_limit.state` 가 `limited`·`unlimited` 인 것만 한 표로 센다 — `unknown`, 키
# 없음, 객체가 아니거나 어휘 밖인 값은 표가 없고 경고도 내지 않는다. `source` 는 판정에
# 쓰지 않는다. limited 표가 하나라도 있으면 limited, 없고 unlimited 표가 있으면
# unlimited, 표가 없으면 null(형태 추정으로 판정한다).
def rt_pub5($c; $orgs; $fresh; $g):
  if $fresh | not then null
  else [rt_uaccts($c)[] | select(rt_group_of($orgs; .id) == $g) | .five_hour_limit
         | select(type == "object") | .state | select(. == "limited" or . == "unlimited")] as $v
       | if any($v[]; . == "limited") then "limited"
         elif any($v[]; . == "unlimited") then "unlimited"
         else null end end;

# 발행 판정과 형태 추정의 합성. 발행 판정이 없으면 추정 결과를 바이트 그대로 돌려준다.
# 있으면 추정 전 창 `$W` 에서 5시간 창만 정한다 — limited 는 관측된 창 그대로, unlimited
# 는 관측과 프레임 판독보다 우선한 한도 없음 창이고, 둘 다 `basis: "published"` 를 싣는다.
# `mismatch` 는 추정이 내렸을 판정이 발행 판정과 다를 때 그 추정 판정(한도 없음이면 그
# 근거 `absent`·`evidence`, 아니면 `limited`)이고 같으면 null 이다.
def rt_five_win($c; $orgs; $fresh; $g; $W; $ev):
  rt_unl_win($c; $orgs; $fresh; $g; $W; $ev) as $E
  | rt_pub5($c; $orgs; $fresh; $g) as $p
  | (if $E.five_hour.state == "unlimited" then $E.five_hour.basis else "limited" end) as $guess
  | if $p == null then $E
    elif $p == "limited" then
      $W + {five_hour: ($W.five_hour + {basis: "published", mismatch: (if $guess == "limited" then null else $guess end)})}
    else
      (if $W.five_hour.observed != null then $W.five_hour else $W.seven_day end) as $o
      | $W + {five_hour: {state: "unlimited", u_bp: 0, resets_at: null, observed: $o.observed, source: $o.source,
                          basis: "published", mismatch: (if $guess == "limited" then "limited" else null end)}}
    end;

def rt_gview($c; $orgs; $fresh; $inv; $items; $g; $ev):
  [$items[] | select(rt_group_of($orgs; .account) == $g)] as $gi
  | {group: $g,
     windows: (reduce rt_wins[] as $w ({};
       .[$w] = (rt_cands($c; $orgs; $fresh; $g; $w) | (if length == 0 then null else max_by([.observed, .u]) end) | rt_wstate($c)))
       | rt_five_win($c; $orgs; $fresh; $g; .; $ev)),
     sigma: (reduce rt_wins[] as $w ({}; .[$w] = ([$gi[] | (.reservation_bp[$w]? // 0)] | add // 0))),
     count: ($gi | length),
     reserved: any($inv[]; (rt_group_of($orgs; .id) == $g) and (.interactive_reserved == true)),
     passes: rt_gpasses($c; $orgs; $fresh; $g)};
# 표본 증거 없이 부르는 판(시험과 증거를 모르는 호출자).
def rt_gview($c; $orgs; $fresh; $inv; $items; $g): rt_gview($c; $orgs; $fresh; $inv; $items; $g; {});

def rt_class_of($G; $ex):
  if $ex != null or any($G.windows[]; .state == "exhausted") then "X"
  elif any($G.windows[]; .state == "unknown") then "U"
  elif any($G.windows[]; .state == "reset_elapsed") then "R"
  else "K" end;
def rt_ueff($x): if $x.state == "reset_elapsed" then 0 else $x.u_bp end;
# 판정에 참여하지 않는 창 — 사용량 문서가 5시간 창이 없다고 알린 한도 없음(`absent`)과
# 발행 판정이 한도 없음이라고 알린 창(`published`)이다. 표본 증거로 내린 한도 없음은
# 추정이라 사용률 0 인 창으로 검사를 그대로 받는다.
def rt_skip5($x): ($x.state == "unlimited") and (($x.basis == "absent") or ($x.basis == "published"));
def rt_rem($G):
  [rt_wins[] as $w | ($G.windows[$w]) as $x | select(rt_skip5($x) | not)
    | 10000 - (if $x.state == "reset_elapsed" then 0 elif $x.state == "unknown" then 10000 else $x.u_bp end) - $G.sigma[$w]]
  | min;

def rt_kv($c; $kind; $w):
  ($c.config.k[$kind][$w] // $c.config.k.default[$w]) | if rt_isint then . else error("config.k") end;
# 단계 비용 조회. 그룹·부류 칸 → 부류 칸 → 기본값의 첫 숫자와 그 출처다. 그룹 칸은
# 부류마다 따로이므로 한 그룹에 다른 부류 표본만 있으면 그 값이 새지 않는다.
def rt_cost($c; $w; $kind; $g):
  ($c.config.c[$w]) as $cw
  | (if (($cw.by_group // null) | type) == "object" and (($cw.by_group[$g] // null) | type) == "object"
        and ($cw.by_group[$g][$kind] // null) != null
     then {v: $cw.by_group[$g][$kind], source: "group-kind"}
     elif ($cw.by_kind[$kind] // null) != null then {v: $cw.by_kind[$kind], source: "kind"}
     else {v: $cw.default, source: "default"} end)
  | if (.v | type) == "number" then {bp: (.v | rt_bp), source: .source} else error("config.c") end;
# 종류 `$kind` 의 스테이지 하나가 그룹 `$g` 에 얹을 창별 예약. 입장 판정의 예약, 대여
# 검사의 예약, 양보 판정이 세는 앞선 대기자의 몫이 모두 이 식에서 나온다.
def rt_res_of($c; $kind; $g):
  reduce rt_wins[] as $w ({}; .[$w] = (rt_kv($c; $kind; $w) * rt_cost($c; $w; $kind; $g).bp));
# 이번 요청 하나가 그룹 `$g` 에 얹을 창별 예약. `rt_admit_core` 와 같은 계산이다.
def rt_res($c; $g):
  rt_res_of($c; (($c.request.kind // "") | tostring); $g);

# 대여 입장의 단단한 검사. 첫 실패의 사유, 모두 통과면 null 이다. `$d` 는 발행된 결정,
# `$uw` 는 사용량 행의 두 창, `$res` 는 이번 입장 하나의 예약이다. 결정의 신선도(H1),
# 차용 기록 `none`(H2), 7일 상한(H3), 5시간 5000(H4), 그룹 창 미상 없음(H5) 과 차용
# 안전망 두 칸을 본다. 미상 그룹을 한 번 들이는 `count == 0` 허용은 쓰지 않는다.
# 숫자가 아닌 칸은 모두 실패다.
def rt_lend_why($c; $d; $uw; $G; $res):
  def num: type == "number";
  def win_ok($w): (($uw[$w]? // null) | type) == "object" and ($uw[$w].observed_at_epoch | num)
                  and ($c.now - $uw[$w].observed_at_epoch <= 300);
  if ($d | type) != "object" then "no-decision"
  elif $d.state != "open" then "closed"
  elif ($d.evaluated_at_epoch | num | not) or ($c.now - $d.evaluated_at_epoch > 180) then "decision-stale"
  elif $d.net_armed != true then "net-disarmed"
  elif $d.donor_ready != true then "no-donor"
  elif (($uw | type) != "object") or (all(rt_wins[]; . as $w | rt_skip5($G.windows[$w]) or win_ok($w)) | not) then "window-stale"
  elif ($d.resets_at_epoch | num | not) or ($uw.seven_day.resets_at_epoch | num | not)
       or ($d.resets_at_epoch - $uw.seven_day.resets_at_epoch > 120) or ($uw.seven_day.resets_at_epoch - $d.resets_at_epoch > 120)
       or ($c.now >= $uw.seven_day.resets_at_epoch) or ($c.now >= $d.resets_at_epoch) then "resets-drift"
  elif (($c.borrow // {}).state // "absent") != "none" then "borrow"
  elif any($G.windows[]; .state == "unknown") then "window-unknown"
  elif ($d.ceiling_bp | num | not) or ($res | type) != "object"
       or (rt_ueff($G.windows.seven_day) + $G.sigma.seven_day + $res.seven_day > $d.ceiling_bp) then "ceiling"
  elif (rt_skip5($G.windows.five_hour) | not) and (rt_ueff($G.windows.five_hour) + $G.sigma.five_hour + $res.five_hour > 5000) then "five-hour-cap"
  else null end;

# 발행 예비분 술어. 발행 전용 행이 새로 입장하지 못하는 첫 원인, 모두 통과면 null 이다.
# `$ua` 는 그 행의 사용량 행, `$v` 는 그 행의 기본 보기, `$G` 는 그룹 보기다. 사용량 행이
# 없으면 로그인·디렉터리 대조를 할 수 없고 그룹도 조직 그룹이 아니므로 맨 앞에서 닫는다.
# 차용 상태·σ·FIFO·`cap_bp` 는 보지 않는다 — 계정 하나에 고정된 기동에는 고를 대안이 없다.
def rt_publish_why($c; $ua; $v; $G):
  if $ua == null then "usage-row-missing"
  elif $v.login_bad then "logged-out"
  elif $v.mismatch then "mismatch"
  elif (rt_fresh($c) | not) then "usage-stale"
  elif any($G.windows[]; .state == "unknown") then "window-unknown"
  elif $v.exhausted_until != null or any($G.windows[]; .state == "exhausted") then "exhausted"
  elif rt_ueff($G.windows.seven_day) >= rt_publish_cap_bp then "reserve"
  else null end;

def rt_aview($c; $orgs; $fresh; $gv; $donors; $bgroups; $borrow_reserved):
  (.) as $a
  | ([rt_uaccts($c)[] | select(.id == $a.id)] | .[0]) as $ua
  | rt_group_of($orgs; $a.id) as $g
  | $gv[$g] as $G
  | (if $ua != null and (($ua.exhausted_until_epoch | type) == "number") and ($ua.exhausted_until_epoch > $c.now)
     then $ua.exhausted_until_epoch else null end) as $ex
  | {id: $a.id, config_dir: $a.config_dir, unattended: $a.unattended, interactive_reserved: $a.interactive_reserved,
     group: $g, group_reserved: $G.reserved, exhausted_until: $ex,
     mismatch: ($ua != null and (($ua.config_dir | type) == "string") and ($ua.config_dir != $a.config_dir)),
     login_bad: ($fresh and $ua != null and (($ua.login | type) == "string") and ($ua.login != "ok")),
     class: rt_class_of($G; $ex),
     remaining_bp: rt_rem($G)} as $v
  | $v
  + (if any($donors[]; . == $a.id) then {borrowed: "donor"}
     elif any($bgroups[]; . == $g) then {borrowed: "group"}
     else {} end)
  # 차용 표지가 붙은 보기 가운데 묶음 예약이 차용하는 레인의 행에서만 나온 묶음의 것에만
  # 붙는다(차용 예약 묶음은 차용 묶음의 부분집합이다). `group_reserved` 값은 그대로라 보통
  # 입장·유지 사다리는 이 표지를 읽지 않고, 재개의 차용 대기, 급한 재개의 기증 그룹 술어,
  # 이관 고정 입장, 이관 후보 거절 사유가 읽는다. 그 밖의 보기는 바이트가 그대로다.
  + (if (any($donors[]; . == $a.id) or any($bgroups[]; . == $g)) and any($borrow_reserved[]; . == $g)
     then {reserved_by_borrow: true} else {} end)
  # 대여 등록 행에만 붙는다 — 등록 아닌 행의 보기는 바이트가 그대로다. 결정은 신선한
  # 사용량 파일의 것만 읽고, 예약을 셀 수 없는 설정이면 닫힘이다.
  + (if ($a | rt_enrolled) then
       (if $fresh and $ua != null and (($ua.lending | type) == "object") then $ua.lending else null end) as $d
       | (if $ua != null and (($ua.windows | type) == "object") then $ua.windows else null end) as $uw
       | (try rt_res($c; $g) catch null) as $res
       | (if $res == null then "reservation" else rt_lend_why($c; $d; $uw; $G; $res) end) as $why
       | {lend_enrolled: true, lend: {ok: ($why == null), why: $why, dec: $d, win: $uw, res: $res}}
     else {} end)
  # 발행 전용 행에만 붙는다. 키가 있는데 거짓이 아니면서 발행 전용 행도 아닌 행(연성 결함)은
  # 표지 하나만 받아 고정 행의 종류에서 대여 등록으로 읽히지 않는다. 키가 없거나 거짓인 행의
  # 보기는 바이트가 그대로다.
  + (if ($a | rt_publish_row) then {publish_row: true, publish: {why: rt_publish_why($c; $ua; $v; $G), ua: ($ua != null)}}
     elif ($a | has("publish_only")) and $a.publish_only != false then {publish_defect: true}
     else {} end);

# 비용 설정과 표본 한 줄의 형 검사. 비용 표와 한도 없음의 표본 증거가 함께 쓴다.
def rt_cost_cfg_ok:
  if type != "object" then false
  elif ((.floor | type) != "object") or ((.hygiene | type) != "object") then false
  else (.max_age_s | type) == "number" and (.max_n | rt_isint) and .max_n >= 1 and (.min_n | rt_isint) and .min_n >= 1
       and ((.floor.five_hour | type) == "number") and ((.floor.seven_day | type) == "number")
       and ((.hygiene.min_frames | type) == "number") and ((.hygiene.min_cover | type) == "number") end;
def rt_cost_win_ok:
  (type == "object") and ((.u0 | type) == "number") and ((.u1 | type) == "number") and .u0 >= 0 and .u1 <= 1
  and (.n | rt_isint) and .n >= 0 and ((.r0 | type) == "number") and ((.r1 | type) == "number");
def rt_cost_sample_ok($now):
  if type != "object" or .schema != rt_cost_schema then false
  elif ((.run_id | type) != "string") or ((.log | type) != "string") then false
  elif (.kind as $k | any(rt_cost_kinds[]; . == $k)) | not then false
  elif (.account | rt_cost_acct_ok) | not then false
  elif ((.t_start | type) != "number") or ((.t_end | type) != "number") then false
  elif .t_start > .t_end or .t_end > ($now + 300) then false
  elif (.windows | type) != "object" then false
  else (.windows) as $ws | all(rt_wins[]; ($ws[.] // null) as $x | $x == null or ($x | rt_cost_win_ok)) end;

# 5시간 한도 없음의 표본 증거 `{<그룹>: "limited" | "unlimited"}`. 저장소의 표본을
# 살아 있는 표본과 같은 형 검사·같은 키(런·로그) 중복 제거로 읽되 나이로 거르지 않는다 —
# 쉬는 한도 없는 계정의 증거가 비용 칸의 기한과 함께 사라지지 않게 하려는 것이다.
# 그룹마다 주간 판독을 실은 가장 최근 표본(같은 끝 시각이면 5시간 판독을 실은 쪽)에
# 5시간 판독이 있으면 한도 있음이다. 없으면 5시간 판독을 실은 가장 최근 표본(같은 끝
# 시각이면 해제 시각이 늦은 쪽)의 해제 시각이 아직 오지 않았을 때 한도 있음, 지났거나
# 그런 표본이 없으면 한도 없음이다. 주간 판독을 실은 표본이 없는 그룹은 표에 없다.
# 설정이나 표본 원문을 쓸 수 없으면 빈 표이고, 어느 입력에서도 오류를 내지 않는다.
def rt_unl_evidence($c):
  def has5: (.windows.five_hour | type) == "object";
  ($c.config.cost // null) as $k
  | if (($k | rt_cost_cfg_ok) | not) or (($c.cost_samples | type) != "string") or (($c.now | type) != "number") then {}
    else rt_orgs($c) as $orgs
      | [$c.cost_samples | split("\n")[] | (fromjson? // null) | select(rt_cost_sample_ok($c.now))]
      | (reduce .[] as $s ({}; .[[$s.run_id, $s.log] | tojson] = $s)) | [.[]]
      | group_by(rt_group_of($orgs; .account))
      | reduce .[] as $gs ({};
          ([$gs[] | select((.windows.seven_day | type) == "object")]
           | max_by([.t_end, (if has5 then 1 else 0 end)])) as $l7
          | if $l7 == null then .
            elif ($l7 | has5) then .[rt_group_of($orgs; $l7.account)] = "limited"
            else ([$gs[] | select(has5)] | max_by([.t_end, .windows.five_hour.r1])) as $l5
              | .[rt_group_of($orgs; $l7.account)] = (if $l5 != null and $l5.windows.five_hour.r1 > $c.now then "limited" else "unlimited" end)
            end)
    end;

def rt_prep($schema):
  (.) as $c
  | if ($c.now | rt_isint | not) then error("now") else . end
  | rt_fresh($c) as $fresh
  | rt_orgs($c) as $orgs
  | (if $c.inventory.state == "valid" then [($c.inventory.accounts // [])[]] else [] end) as $inv
  | rt_items($c) as $items
  | ([($c.leases.items // [])[] | select((.run_id == $c.request.run_id) and (.lineage == $c.request.lineage))] | .[0]) as $own
  | ([$inv[] | rt_group_of($orgs; .id)] + [$items[] | rt_group_of($orgs; .account)]
     + (if $own != null then [rt_group_of($orgs; $own.account)] else [] end)
     + (if (($c.request.bound_account | type) == "string") and $c.request.bound_account != "" then [rt_group_of($orgs; $c.request.bound_account)] else [] end)
     | unique) as $gids
  | rt_unl_evidence($c) as $ev
  | (reduce $gids[] as $g ({}; .[$g] = rt_gview($c; $orgs; $fresh; $inv; $items; $g; $ev))) as $gv
  | ($c.borrow // {"state": "absent"}) as $b
  | (if ($b | rt_borrowing)
     then [$inv[] | select((.id == $b.donor.id) or (.config_dir == $b.donor.config_dir)) | .id]
     else [] end) as $donors
  | (if ($b | rt_borrowing)
     then ([$donors[] | rt_group_of($orgs; .)] + [rt_group_of($orgs; $b.donor.id)] | unique)
     else [] end) as $bgroups
  # 차용 때문에만 예약된 묶음. 차용하는 레인의 행은 설정 디렉터리가 차용 기록의
  # `lane_config_dir` 과 같은 인벤토리 행과 사용량 행이고, 그런 행이 없으면 계정 id
  # `cc` 다 — cc-lane 이 레인의 사용량 행을 찾는 규칙과 같다. 차용 묶음 가운데 예약을
  # 만드는 인벤토리 행(`interactive_reserved == true`)이 하나 이상 있고 그 행이 모두 레인
  # 행인 묶음이다. 레인 아닌 예약 행이 하나라도 있으면 진짜 예약이라 들지 않는다.
  | (if ($b | rt_borrowing)
     then ([$inv[] | select(.config_dir == $b.lane_config_dir) | .id]
           + [rt_uaccts($c)[] | select(.config_dir == $b.lane_config_dir) | .id] | unique) as $ln
       | (if ($ln | length) == 0 then ["cc"] else $ln end) as $lane_ids
       | [$bgroups[] as $g
          | [$inv[] | select((rt_group_of($orgs; .id) == $g) and (.interactive_reserved == true)) | .id] as $rs
          | select(($rs | length) > 0 and all($rs[]; . as $r | any($lane_ids[]; . == $r)))
          | $g]
     else [] end) as $borrow_reserved
  | {c: $c, schema: $schema, fresh: $fresh, orgs: $orgs, items: $items, groups: $gv,
     lend_groups: ([$inv[] | select(rt_enrolled) | rt_group_of($orgs; .id)] | unique),
     pin: (if (($c.seat.lane? // null) | type) == "string" and $c.seat.lane != "" then $c.seat.lane else null end),
     # 고정의 출처와 이관 가능. 출처는 고정이 있고 문맥이 두 값 가운데 하나를 실었을
     # 때만이다 — `fleet-lane` 에서 얻은 고정에는 출처가 없다.
     pin_source: (if (($c.seat.lane? // null) | type) == "string" and $c.seat.lane != ""
                     and (($c.seat.pin_source? // null) == "host" or ($c.seat.pin_source? // null) == "run-record")
                  then $c.seat.pin_source else null end),
     migratable: ($c.request.migratable? == true),
     accounts: ([$inv[] | rt_aview($c; $orgs; $fresh; $gv; $donors; $bgroups; $borrow_reserved)] | sort_by(.id)),
     okey: (if (($c.request.run_id | type) == "string") and (($c.request.lineage | type) == "string")
            then rt_key($c.request.run_id; $c.request.lineage) else null end),
     own: $own,
     own_corrupt: ([($c.leases.corrupt // [])[] | select(.key != null)] as $cs
                   | if (($c.request.run_id | type) == "string") and (($c.request.lineage | type) == "string")
                     then ([$cs[] | select(.key == rt_key($c.request.run_id; $c.request.lineage)) | .path] | .[0])
                     else null end),
     table_corrupt: ($c.leases.state == "corrupt"),
     borrow_corrupt: ($b.state == "corrupt"),
     shift: ($c.request.kind == "shift")};

def rt_need_cap: if (.config.cap_bp | rt_isint | not) then error("config.cap_bp") else . end;

# 비용 표 — 저장소의 표본에서 창마다 부류 칸과 그룹·부류 칸의 값. 순수하다. 설정이
# 없거나 숫자가 아니거나 표본 원문이 문자열이 아니면 빈 표이고, 그러면 조회는 모두
# 기본값으로 떨어진다 — 추정기의 결함이 판정을 막지 않는다.
def rt_cost_empty: {five_hour: {by_kind: {}, by_group: {}}, seven_day: {by_kind: {}, by_group: {}}};

# 같은 그룹 표본의 구간 겹침으로 정한 분모 m = (길이 + 겹침 합) / 길이. 입력은 한
# 그룹의 표본 배열이다. 시작 순으로 늘어놓고 앞으로 훑다가 시작이 자기 끝을 넘는
# 표본에서 멈춘다. 길이 0 인 표본의 m 은 1 이다(위생에서 빠진다).
def rt_cost_m:
  sort_by(.t_start) | . as $s | length as $n
  | (reduce range(0; $n) as $i ([range(0; $n) | 0];
       reduce (label $out | range($i + 1; $n) as $j
               | if $s[$j].t_start >= $s[$i].t_end then break $out
                 else {j: $j, o: (([$s[$i].t_end, $s[$j].t_end] | min) - $s[$j].t_start)} end) as $x
         (.; .[$i] += $x.o | .[$x.j] += $x.o))) as $ov
  | [range(0; $n) as $i | $s[$i] + {m: (if $s[$i].len > 0 then ($s[$i].len + $ov[$i]) / $s[$i].len else 1 end)}];

# 창 판독 하나의 위생. 나눗셈 없이 쓴다 — 길이 0 인 표본이 오류 없이 빠지도록.
def rt_cost_hyg($h; $x):
  ($x.n >= $h.min_frames) and (.len > 0) and (($x.t0 | type) == "number") and (($x.t1 | type) == "number")
  and (($x.t1 - $x.t0) >= ($h.min_cover * .len)) and ($x.r0 == $x.r1) and ($x.u1 >= $x.u0);

# 칸 하나. 입력은 `{t_end, v}` 배열이다. 최신 `max_n` 개의 중앙값(짝수면 가운데 둘의
# 평균)을 창 바닥값 아래로 내리지 않는다. 표본이 `min_n` 개보다 적으면 null.
def rt_cost_cell($k; $w):
  (sort_by(.t_end) | .[-$k.max_n:]) as $xs
  | if ($xs | length) < $k.min_n then null
    else ($xs | map(.v) | sort) as $v | ($v | length) as $n
      | (if $n % 2 == 1 then $v[($n - 1) / 2] else ($v[$n / 2 - 1] + $v[$n / 2]) / 2 end) as $med
      | {value: ([$k.floor[$w], $med] | max), n: $n, oldest: ($xs | map(.t_end) | min)} end;

# 칸과 문턱 비율이 함께 쓰는 살아 있는 표본. 같은 키는 마지막 줄이 이기고, 겹침
# 분모 m 을 붙인 뒤 `max_age_s` 안에 끝난 것만 남긴다. 호출자가 `$k` 의 설정과
# 표본 원문·`now` 의 형을 먼저 확인한다.
def rt_cost_live($c; $k):
  rt_orgs($c) as $orgs
  | [$c.cost_samples | split("\n")[] | (fromjson? // null) | select(rt_cost_sample_ok($c.now))]
  | (reduce .[] as $s ({}; .[[$s.run_id, $s.log] | tojson] = $s)) | [.[]]
  | map(. + {g: rt_group_of($orgs; .account), len: (.t_end - .t_start)})
  | [group_by(.g)[] | rt_cost_m[]]
  | map(select(.t_end >= ($c.now - $k.max_age_s)));

def rt_cost_table($c):
  ($c.config.cost // null) as $k
  | if (($k | rt_cost_cfg_ok) | not) or (($c.cost_samples | type) != "string") or (($c.now | type) != "number") then rt_cost_empty
    else rt_cost_live($c; $k) as $live
      | reduce rt_wins[] as $w (rt_cost_empty;
          [$live[] | (.) as $s | ($s.windows[$w] // null) as $x
            | select($x != null) | select($s | rt_cost_hyg($k.hygiene; $x))
            | {g: $s.g, kind: $s.kind, t_end: $s.t_end, v: (($x.u1 - $x.u0) / $s.m)}] as $vs
          | reduce ($vs | group_by(.kind))[] as $kv (.;
              ($kv | rt_cost_cell($k; $w)) as $cell
              | if $cell == null then . else .[$w].by_kind[$kv[0].kind] = $cell end)
          | reduce ($vs | group_by([.g, .kind]))[] as $gv (.;
              ($gv | rt_cost_cell($k; $w)) as $cell
              | if $cell == null then . else .[$w].by_group[$gv[0].g][$gv[0].kind] = $cell end))
    end;

# 실측 합 비율의 재료. 두 창이 모두 위생을 통과한 살아 있는 표본마다 그 그룹과 두
# 창의 증가량 `{g, d5, d7}` 을 표본 순으로 늘어놓는다. 설정이나 표본을 쓸 수 없으면
# null 이다. 실측 합 비율의 계산이 표본 원문을 파싱하는 곳은 여기 한 곳이다.
def rt_rho_parts($c):
  ($c.config.cost // null) as $k
  | ($c.config.rest_min_mass // null) as $mm
  | if (($k | rt_cost_cfg_ok) | not) or (($c.cost_samples | type) != "string") or (($c.now | type) != "number")
       or (($mm | type) != "number") then null
    else [rt_cost_live($c; $k)[] | (.) as $s
           | ($s.windows.five_hour // null) as $x5 | ($s.windows.seven_day // null) as $x7
           | select($x5 != null and $x7 != null)
           | select(($s | rt_cost_hyg($k.hygiene; $x5)) and ($s | rt_cost_hyg($k.hygiene; $x7)))
           | {g: $s.g, d5: (($x5.u1 - $x5.u0) / $s.m), d7: (($x7.u1 - $x7.u0) / $s.m)}]
    end;

# 재료 배열 `$ds` 의 합 비율 Σd7 / Σd5. Σd5 가 최소 질량에 못 미치거나 0 이하이면 null 이다.
def rt_rho_sum($c; $ds):
  ($ds | map(.d5) | add) as $s5
  | if $s5 == null or $s5 < $c.config.rest_min_mass or $s5 <= 0 then null
    else (($ds | map(.d7) | add) / $s5) end;

# 실측 합 비율 Σd7 / Σd5. `$g` 가 null 이 아니면 그 그룹의 표본만 더한다. 설정이나
# 표본이 쓸 수 없거나 Σd5 가 최소 질량에 못 미치거나 0 이하이면 null 이다.
def rt_rho_measured($c; $g):
  rt_rho_parts($c) as $ds
  | if $ds == null then null else rt_rho_sum($c; [$ds[] | select($g == null or .g == $g)]) end;

# 그룹별 실측 합 비율 표 `{<그룹>: 비율 또는 null}`. 표본 원문을 한 번만 파싱해,
# 그룹마다 `rt_rho_measured($c; <그룹>)` 과 같은 값을 담는다. 표본이 없는 그룹은 키가
# 없다. 한 문맥에서 여러 그룹·계정의 M7 을 셀 때 이 표를 한 번 만들어 넘긴다.
def rt_rho_groups($c):
  rt_rho_parts($c) as $ds
  | if $ds == null then {}
    else reduce ([$ds[] | .g | select(type == "string")] | unique)[] as $g ({};
           .[$g] = (try rt_rho_sum($c; [$ds[] | select(.g == $g)]) catch null))
    end;

# 그룹 `$g` 의 실측 합 비율을 표 `$rg` 에서 찾는다. 그룹 이름이 문자열이 아니면 표를
# 쓰지 않고 `rt_rho_measured` 로 직접 센다.
def rt_rho_pick($rg; $c; $g):
  if ($g | type) == "string" then ($rg[$g] // null) else (try rt_rho_measured($c; $g) catch null) end;

# 쉼 문턱의 비율 ρ. 모든 그룹의 실측 합 비율이고, 셀 수 없으면 출하 기본 비율로
# 대신한다. 어느 경우에도 오류를 내지 않는다 — 비율이 판정을 멈추게 하지 않도록.
def rt_rest_rho($c):
  {v: ($c.config.c.seven_day.default / $c.config.c.five_hour.default), source: "default"} as $dflt
  | rt_rho_measured($c; null) as $v
  | if $v == null then $dflt else {v: $v, source: "measured"} end;

# 표를 문맥의 `config.c` 위에 얹는다. 표의 칸이 주입된 같은 칸을 이긴다. 빈 창은
# 건드리지 않는다.
def rt_cost_apply:
  rt_cost_table(.) as $t
  | reduce rt_wins[] as $w (.;
      if ($t[$w].by_kind == {}) and ($t[$w].by_group == {}) then .
      else .config.c[$w].by_kind = ((.config.c[$w].by_kind // {}) + ($t[$w].by_kind | map_values(.value)))
        | .config.c[$w].by_group = ((.config.c[$w].by_group // {}) * ($t[$w].by_group | map_values(map_values(.value))))
      end);

def rt_admit_core($c; $G; $ex):
  (($c.request.kind // "") | tostring) as $kind
  | (reduce rt_wins[] as $w ({}; .[$w] = rt_cost($c; $w; $kind; $G.group))) as $cost
  | rt_res_of($c; $kind; $G.group) as $res
  | $G.windows as $W
  | (if $ex != null or any($W[]; .state == "exhausted") then
      {admitted: false, admitted_as: null, reservation_bp: $res, failed: ["exhausted"],
       ready_at: (if $ex != null then $ex
                  else ([$W[] | select(.state == "exhausted") | .resets_at] | if any(.[]; type != "number") then null else max end) end)}
    elif any($W[]; .state == "unknown") then
      {admitted: ($G.count == 0), admitted_as: "unknown", reservation_bp: $res,
       failed: (if $G.count == 0 then [] else ["unknown-concurrency"] end), ready_at: null}
    else
      ([rt_wins[] as $w | select(rt_skip5($W[$w]) | not) | select(rt_ueff($W[$w]) + $G.sigma[$w] + $res[$w] > 10000) | $w]
       + (if (rt_skip5($W.five_hour) | not) and (rt_ueff($W.five_hour) >= $c.config.cap_bp) then ["cap"] else [] end)) as $f
      | {admitted: (($f | length) == 0), admitted_as: "known", reservation_bp: $res, failed: $f,
         ready_at: (if ($f | length) == 0 then null
                    else ([$f[] | (if . == "cap" then "five_hour" else . end) as $w | $W[$w].resets_at]
                          | if any(.[]; (type != "number") or (. <= $c.now)) then null else max end) end)}
    end)
  + {cost: $cost};

# 최대 소진량 M7 의 재료 `{k_ppm, u5_bp, t5_s, p5}`. k 는 요청 종류 비용비, 출하 기본
# 비용비, 그 그룹의 실측 합 비율 가운데 수로 셀 수 있는 것의 최댓값이고, `k_ppm` 은
# k × 1000000 의 올림 정수다. 5시간 창을 모르면(상태 unknown, 또는 사용률·리셋 시각이
# 수가 아님) `u5_bp`·`t5_s` 가 null, 지금 쓰는 창이 없으면(reset_elapsed, 또는 창 리셋이
# 지금이거나 지남) 둘 다 0, 그 밖은 창의 사용률과 창 리셋까지 남은 초다. `p5` 는 지금
# 만료되지 않은 5시간(five_hour·both) 리셋권 수다. 5시간 창이 unlimited 이거나 k 를 셀
# 수 없으면 null 이다. 형이 맞지 않는 입력에도 오류를 내지 않는다. `rho` 는 그 그룹의
# 실측 합 비율을 내는 식이고, 5시간 창이 unlimited 가 아닐 때만 셈한다.
def rt_m7r($c; $G; $cost; rho):
  (try ($G.windows.five_hour // null) catch null) as $x
  | if (($x | type) == "object") and ($x.state == "unlimited") then null
    else
      ([(try (if (($cost.five_hour.bp | type) == "number") and ($cost.five_hour.bp > 0)
                 and (($cost.seven_day.bp | type) == "number")
              then $cost.seven_day.bp / $cost.five_hour.bp else null end) catch null),
        (try ($c.config.c.seven_day.default as $a | $c.config.c.five_hour.default as $b
              | if (($a | type) == "number") and (($b | type) == "number") and ($b > 0) then $a / $b else null end) catch null),
        (try rho catch null)]
       | map(select(type == "number"))) as $ks
      | if ($ks | length) == 0 then null
        else (try ($c.now | if type == "number" then . else null end) catch null) as $now
          | (if (($x | type) != "object") or ($x.state == "unknown") or ($now == null) then {u5_bp: null, t5_s: null}
             elif $x.state == "reset_elapsed" then {u5_bp: 0, t5_s: 0}
             elif (($x.u_bp | type) != "number") or (($x.resets_at | type) != "number") then {u5_bp: null, t5_s: null}
             elif (($x.resets_at - $now) | floor) <= 0 then {u5_bp: 0, t5_s: 0}
             else {u5_bp: $x.u_bp, t5_s: (($x.resets_at - $now) | floor)} end) as $w
          | (try (if $now == null then 0
                  else [($G.passes // [])[]
                        | select((.kind == "five_hour" or .kind == "both")
                                 and ((.expires_at_epoch | type) == "number") and (.expires_at_epoch > $now))]
                       | length end) catch 0) as $p5
          | {k_ppm: (($ks | max) * 1000000 | ceil), u5_bp: $w.u5_bp, t5_s: $w.t5_s, p5: $p5}
        end
    end;

# 실측 합 비율을 그 그룹에 대해 직접 세는 `rt_m7r`.
def rt_m7($c; $G; $cost): rt_m7r($c; $G; $cost; rt_rho_measured($c; $G.group));

# `$t` 초 동안의 최대 소진량 M7(t)(주간 bp, 실수) = k × X5(t). X5 는 그 동안 쓸 수 있는
# 5시간 소진량이다 — 창을 모르면 지금 창 하나와 그 뒤 새 창 수, 지금 쓰는 창이 없으면
# 새 창 수, 그 밖은 지금 창의 남은 몫과 창 리셋 뒤의 새 창 수만큼 10000 씩이고, 어느
# 경우에도 5시간 리셋권마다 10000 을 더한다. k 는 `k_ppm` / 1000000 으로 셈한다.
def rt_m7_burn($m; $t):
  ([0, $t] | max) as $tt
  | ((if ($m.u5_bp == null) or ($m.t5_s == null) then 10000 * (1 + (($tt / 18000) | ceil))
      elif $m.t5_s <= 0 then 10000 * (($tt / 18000) | ceil)
      else ([0, 10000 - $m.u5_bp] | max) + 10000 * ((([0, $tt - $m.t5_s] | max) / 18000) | ceil) end)
     + 10000 * $m.p5) * $m.k_ppm / 1000000;

# 버려질 한도 W7(bp). 주간 정기 리셋까지 최대 소진량 M7 만큼 써도 그때 남아 사라지는
# 양이다. 리셋 전에 만료되는 주간 리셋권은 만료 직전에 눌렀을 때 그 뒤 남은 시간 동안
# 5시간 창을 모르는 식의 M7 만큼 써도 남는 양을 후보로 더하고, 후보 가운데 최댓값을
# 정수로 반올림해 `remaining_bp` 동률 깨기를 가로채지 않는다. 주간 창이 known 이 아니거나
# 주간 리셋 시각이 수가 아니거나 지났거나 M7 을 셀 수 없으면(5시간 한도 없음 포함) 0 이다.
# `m7` 은 그 그룹의 `rt_m7` 결과를 내는 식이고, 주간 창이 위 조건을 통과할 때만 셈한다.
def rt_w7m($c; $G; m7):
  $G.windows.seven_day as $x
  | if ($x.state != "known") or (($x.resets_at | type) != "number") or ($x.resets_at <= $c.now) then 0
    else m7 as $m
      | if $m == null then 0
        else (10000 - $x.u_bp - $G.sigma.seven_day) as $r7
          | ($x.resets_at - $c.now) as $t
          | ($m + {u5_bp: null, t5_s: null}) as $mo
          | ([($G.passes // [])[]
              | select((.kind == "seven_day" or .kind == "both") and (.expires_at_epoch > $c.now) and (.expires_at_epoch < $x.resets_at))
              | ([0, 10000 - rt_m7_burn($mo; $t - (.expires_at_epoch - $c.now))] | max)]
             + [([0, $r7 - rt_m7_burn($m; $t)] | max)])
          | max | round
        end
    end;

# M7 을 그 그룹에 대해 직접 세는 `rt_w7m`.
def rt_w7($c; $G; $cost): rt_w7m($c; $G; rt_m7($c; $G; $cost));

# 주간 리셋 압력 P(bp/h 정수). 5시간 한도가 없는 그룹의 정렬 키로만 쓰는 필요 속도로,
# 주간 창 끝 `$top` 까지의 잔여(그 그룹 live 임대의 주간 예약을 뺀 것)를 리셋까지 남은
# 시간으로 나눈다. 주간 창이 known 이 아니거나 리셋 시각이 지금보다 뒤가 아니면 0 이다.
# 주간 리셋권은 셈에 넣지 않는다.
def rt_p7($c; $G; $top):
  $G.windows.seven_day as $x
  | if ($x.state != "known") or (($x.resets_at | type) != "number") or ($x.resets_at <= $c.now) then 0
    else (([0, $top - $x.u_bp - $G.sigma.seven_day] | max) * 3600 / ($x.resets_at - $c.now)) | round end;

# 리셋 손실에 쓰는 주간 속도(bp/초). 주간 창이 known 이 아니거나 리셋 시각이 수가 아니거나
# 지금보다 뒤가 아니거나 이번 주에 지난 시간 e 가 0 이하이면 null 이다. 기준점은 문맥
# `history` 의 항목 가운데 그룹이 같고(`rt_group_of` 와 같은 규칙), 세 필드가 수이며, 창
# `rt_hist_win` 보다 앞서 관측되었고, 리셋 시각이 지금 창과 3600초 안으로 같은(같은 주) 것
# 중 관측 시각이 가장 늦은 것이다. 기준점이 있으면 그때부터 지금까지의 기울기(음수는 0)이고
# 출처는 `recent`, 없으면 주 평균 u_bp / e 이고 출처는 `week` 다. 창 조건을 여기서도 다시
# 거는 것은 문맥을 직접 만드는 호출자 때문이다.
def rt_rate7($c; $G):
  $G.windows.seven_day as $x
  | if ($x.state != "known") or (($x.resets_at | type) != "number") or ($x.resets_at <= $c.now) then null
    else (604800 - ($x.resets_at - $c.now)) as $e
      | if $e <= 0 then null
        else ([($c.history // {}) | if type == "object" then to_entries[] else empty end
               | select((.value | type) == "object")
               | select((if ((.value.org_hash | type) == "string") and .value.org_hash != ""
                         then "org:" + .value.org_hash else "acct:" + .key end) == $G.group)
               | .value
               | select(((.u | type) == "number") and ((.resets_at | type) == "number") and ((.observed_at | type) == "number"))
               | select(.observed_at <= $c.now - rt_hist_win)
               | select((.resets_at - $x.resets_at) as $d | (if $d < 0 then 0 - $d else $d end) <= 3600)]
              | max_by(.observed_at)) as $a
          | if $a == null then {source: "week", bp_s: ($x.u_bp / $e)}
            else {source: "recent", bp_s: ([0, ($x.u_bp - ($a.u | rt_bp)) / ($c.now - $a.observed_at)] | max)} end
        end
    end;

# 리셋 손실 L(주간 bp 정수). `rt_rate7` 의 속도로 리셋까지 계속 쓰면 리셋 때 주간 창 끝
# `$top` 아래에 남아 사라지는 몫이다 — `$top` 에서 그 그룹 live 임대의 주간 예약 σ7 과
# 리셋 때까지 쓸 주간 사용을 빼고 0 아래는 0 이다. 출처가 `week` 이면 관측한 주간 사용을
# 7일로 늘린 값을 빼고(이력이 없을 때 반올림까지 같은 답을 내려고 이 식을 따로 둔다),
# `recent` 이면 지금 사용에 최근 속도 × 리셋까지 남은 시간을 더한 값을 뺀다. 주간 창이
# known 이 아니거나 리셋 시각이 수가 아니거나 지금보다 뒤가 아니거나 e 가 0 이하이면 0 이다.
# 5시간 한도가 없는 그룹에만 부른다 — 한도 있는 그룹의 리셋 손실은 W7 이다.
def rt_loss7($c; $G; $top):
  $G.windows.seven_day as $x
  | if ($x.state != "known") or (($x.resets_at | type) != "number") or ($x.resets_at <= $c.now) then 0
    else (604800 - ($x.resets_at - $c.now)) as $e
      | if $e <= 0 then 0
        else rt_rate7($c; $G) as $r
          | if $r.source == "recent"
            then ([0, $top - $G.sigma.seven_day - ($x.u_bp + $r.bp_s * ($x.resets_at - $c.now))] | max) | round
            else ([0, $top - $G.sigma.seven_day - $x.u_bp * 604800 / $e] | max) | round end
        end
    end;

# 관측 줄에 싣는 ρ7(하루당 bp 정수). 5시간 창을 쉬지 않고 채울 때의 하루당 주간 소진
# 상한 k × 48000 의 반올림이고, k 는 `rt_m7` 결과의 `k_ppm` 으로 셈한다. `rt_m7` 이
# null 이면(5시간 한도 없음, 또는 k 를 셀 수 없음) null 이다.
def rt_rho7_bp_d($c; $m):
  if $m == null then null
  else ($m.k_ppm * 48000 / 1000000) | round end;

# 리셋권 종류가 덮는 창. 모르는 종류는 아무 창도 덮지 않는다.
def rt_pass_wins($kind):
  if $kind == "five_hour" then ["five_hour"]
  elif $kind == "seven_day" then ["seven_day"]
  elif $kind == "both" then rt_wins
  else [] end;

# 이 종류의 리셋권을 누르면 오늘의 입장 규칙을 통과하는가. 덮는 창만 리셋 경과로 바꾼
# 사본에 바꾸지 않은 입장 판정을 돌린다. 계정 단위 소진은 넘기지 않는다 — 발행기의
# 소진 시각은 창에서만 오고, 리셋권이 덮지 않는 소진 창은 사본에서도 소진으로 남는다.
def rt_press_ok($c; $G; $kind):
  rt_pass_wins($kind) as $ws
  | if (($ws | length) == 0) or any($G.windows[]; .state == "unknown") then false
    else (reduce $ws[] as $w ($G; if .windows[$w].state == "unlimited" then . else .windows[$w] |= {state: "reset_elapsed", u_bp: 0, resets_at, observed, source} end))
      | rt_admit_core($c; .; null) | .admitted
    end;

# 예비 공급으로 쓸 리셋권. 인식된 종류마다 만료가 가장 이른 것 하나를 보고, 누를 수
# 있는 것 중 만료·종류·id 가 가장 앞선 것이다. 없으면 null.
def rt_pass_pick($c; $G):
  [($G.passes // []) | group_by(.kind)[] | select(.[0].kind as $k | any(rt_pass_wins($k)[]; true))
    | min_by([.expires_at_epoch, .id]) | select(rt_press_ok($c; $G; .kind))]
  | sort_by([.expires_at_epoch, .kind, .id]) | .[0];

# 대기가 앞 턴에 본 리셋권의 기억. 대기 루프가 표지에서 읽어 재질의에 싣는 것이라
# 재질의(`after_wait`)에서만 읽고, 여섯 필드의 형이 맞는 원소만 받는다 — 깨진
# 기억은 기억 없음과 같다.
def rt_seen_in($c):
  if ($c.request.after_wait == true) and (($c.request.reserve_seen | type) == "array") then
    [$c.request.reserve_seen[] | select(type == "object")
      | select(((.group | type) == "string") and ((.account | type) == "string") and ((.id | type) == "string")
               and ((.kind | type) == "string") and ((.expires_at_epoch | type) == "number")
               and ((.pressed_at_epoch == null) or ((.pressed_at_epoch | type) == "number")))
      | {group, account, id, kind, expires_at_epoch, pressed_at_epoch}]
  else [] end;

# 기억을 이번 판독으로 판정한다. 후보 그룹의 원소만 본다 — 한 턴 후보에서 빠진
# 그룹의 원소는 판정 없이 남아 그 그룹이 돌아오는 턴에 판정된다. 한 번 눌린 원소는
# 대기가 끝날 때까지 눌림이다. 새로 눌림으로 보는 것은 파일이 신선하고, 만료 전이고,
# 그 계정이 이번 판독에 보유 목록을 싣고, 그룹 보유 집합에서 빠졌고, 오늘의 보유
# 리셋권으로도 셌을 종류일 때뿐이다. 사용과 `remove` 는 구별되지 않아 둘 다 눌림이다.
# 눌리지 않은 채 만료된 원소는 버리고, 그 밖(아직 보유, 판독 보류)은 그대로 둔다.
def rt_pressed($p; $gs; $mem):
  [$mem[] | (.) as $s
    | if (any($gs[]; . == $s.group) | not) or (($s.pressed_at_epoch | type) == "number") then $s
      elif $p.fresh and ($s.expires_at_epoch > $p.c.now)
           and any(rt_uaccts($p.c)[]; (.id == $s.account) and ((.reset_passes | type) == "object")
                                       and ((.reset_passes.held | type) == "array"))
           and (any(($p.groups[$s.group].passes // [])[]; .id == $s.id) | not)
           and rt_press_ok($p.c; $p.groups[$s.group]; $s.kind)
      then $s + {pressed_at_epoch: $p.c.now}
      elif $s.expires_at_epoch <= $p.c.now then empty
      else $s end];

# 눌린 리셋권 가운데 이 그룹에 지금 누르면 입장이 서는 것. 만료·그룹·id 순 첫째다.
def rt_press_pick_pressed($p; $g; $mem):
  [$mem[] | select((.group == $g) and ((.pressed_at_epoch | type) == "number"))
    | select(rt_press_ok($p.c; $p.groups[$g]; .kind))]
  | sort_by([.expires_at_epoch, .group, .id]) | .[0];

# 예비 대기 봉투가 내보내는 기억. 후보 그룹들의 지금 보유 리셋권과 판정한 기억을 id 로
# 합치고, 같은 id 면 눌림이 이긴다.
def rt_seen_out($p; $gs; $mem):
  [$gs[] as $g | ($p.groups[$g].passes // [])[]
    | {group: $g, account, id, kind, expires_at_epoch, pressed_at_epoch: null}] + $mem
  | group_by(.id)
  | map([.[] | select((.pressed_at_epoch | type) == "number")] + . | .[0]);

# 대기 사유는 지명된 그룹의 후보 항목 전체로 정한다. 모두 소진이면 group-exhausted,
# 하나라도 아니면(미상 동시성이 섞인 것 포함) no-room 이다 — 그룹에 소진 아닌 계정이
# 남아 있으면 그 그룹이 기다리는 이유는 여유 부족이다.
def rt_wait_why($b; $g):
  [$b[] | select(.g == $g)] as $in
  | if ($in | length) > 0 and all($in[]; .why == "x") then "group-exhausted" else "no-room" end;

def rt_classify($schema): rt_prep($schema) as $p | {accounts: $p.accounts, groups: ([$p.groups[]] | sort_by(.group))};
def rt_admit_all($schema):
  rt_need_cap | rt_cost_apply | rt_prep($schema) as $p
  | [$p.accounts[] | (.) as $a
      | rt_admit_core($p.c; $p.groups[$a.group]; $a.exhausted_until) + {account: $a.id, group: $a.group, class: $a.class}];

def rt_av($p; $id): [$p.accounts[] | select(.id == $id)] | .[0];
def rt_policy_ok($a):
  $a != null and ($a.unattended == "enabled") and ($a.group_reserved | not) and ($a.login_bad | not) and ($a.mismatch | not)
  and (($a.borrowed // null) == null);
# 대여 등록 행의 입장과 유지. 등록 행은 `rt_policy_ok` 를 통과하지 못하므로 그 계정의
# 부여는 모두 대여다. 새 입장은 `rt_aview` 가 실어 둔 단단한 검사를 통과해야 하고,
# 유지는 열림과 무관하다 — 살아 있는 대여는 닫힌 뒤에도 끝까지 간다. 다만 소진된 cc 는
# u 계정처럼 유지를 거부하고 한도 뒤 재배정으로 보낸다. 감싸는 `rt_hold_ok` 의 소진
# 조건에 기대지 않도록 이 술어가 그 조건을 스스로 갖는다.
def rt_lend_new_ok($a):
  $a != null and ($a.lend_enrolled == true) and ($a.lend.ok == true) and ($a.login_bad | not) and ($a.mismatch | not);
def rt_lend_hold_ok($a):
  $a != null and ($a.lend_enrolled == true) and ($a.class != "X") and ($a.login_bad | not) and ($a.mismatch | not);
# 발행 전용 행의 유지. 사용량 행이 없으면 로그인·디렉터리 대조가 거짓으로만 읽히므로
# 유지하지 않는다. 살아 있는 임대는 예비분 상한을 넘은 뒤에도 끝까지 간다.
def rt_publish_hold_ok($a):
  $a != null and ($a.publish_row == true) and ($a.publish.ua == true) and ($a.class != "X")
  and ($a.login_bad | not) and ($a.mismatch | not);
def rt_new_ok($a):
  (rt_policy_ok($a) or rt_lend_new_ok($a) or ($a != null and $a.publish_row == true and $a.publish.why == null))
  and ($a.class != "X");
def rt_hold_ok($a):
  $a != null
  and ((($a.unattended == "enabled" or $a.unattended == "draining") and ($a.group_reserved | not)) or rt_lend_hold_ok($a)
       or rt_publish_hold_ok($a))
  and ($a.class != "X") and ($a.login_bad | not);
# 급함. 라우터 코어에서 요청이 급한지 묻는 자리는 이 정의 하나만 쓴다. 요청이 `urgent:
# true`(문맥 수집이 런 디렉터리의 급함 표지로 싣는다)이고 레인 고정이 없을 때만 참이다 —
# 고정 요청은 급한 런이어도 순위·호스트 보류·입장 모두 급하지 않은 요청과 같다.
def rt_urgent($p): ($p.c.request.urgent == true) and ($p.pin == null);
# 공유 차용. 차용 판독이 `borrowed` 이면서 `share: true` 를 실었을 때만이다 — `intent`·
# `returning` 기록과 공유가 아닌 `borrowed` 기록은 기증 그룹을 내주지 않는다.
def rt_urgent_share($p): (($p.c.borrow // {}) | (.state == "borrowed") and (.share == true));
def rt_urgent_donor_g($a): (($a.borrowed // null) == "donor") or (($a.borrowed // null) == "group");
# 급한 요청이 차용 중인 기증 그룹을 쓸 선. 주간은 cc-lane 의 주간 경보선 아래, 5시간은
# 대여 검사의 5시간 선과 같은 값이다. 유지는 cc-lane 의 기증자 경보선 두 갈래에서 멈춘다.
def rt_urgent_donor_cap_bp: 9000;
def rt_urgent_donor_five_bp: 5000;
def rt_urgent_donor_alarm_bp: 9500;
def rt_urgent_donor_alarm5_bp: 9000;
# 기증 그룹 술어에서 두 선을 뺀 부분. 계정 `$a` 가 급한 요청의 기증 그룹 후보가 되지
# 못하는 첫 원인, 모두 통과하면 null 이다. 그룹 예약은 차용 레인 밖의 대화형 예약 계정
# 때문일 때만 원인이다 — `rt_mig_reject` 와 같은 식이라 이관 후보 거절과 같은 답을 낸다.
def rt_urgent_donor_gate($p; $a):
  if (rt_urgent($p) | not) then "not-urgent"
  elif (rt_urgent_share($p) | not) then "no-share"
  elif $a == null then "unknown-account"
  elif (rt_urgent_donor_g($a) | not) then "not-donor"
  elif $a.unattended != "enabled" then "unattended-off"
  elif $a.login_bad then "logged-out"
  elif $a.mismatch then "mismatch"
  elif ($a.lend_enrolled == true) or ($a.publish_row == true) then "lend-or-publish"
  elif $a.group_reserved and ($a.reserved_by_borrow != true) then "group-reserved"
  elif ($p.fresh | not) then "usage-stale"
  elif any($p.groups[$a.group].windows[]; .state == "unknown" or .state == "exhausted") then "window"
  else null end;
# 두 선. 그룹 보기 `$G` 에 예약 `$res` 를 얹은 주간 셈이 주간 선을, 5시간 창이 판정에
# 참여하면 같은 5시간 셈이 5시간 선을 넘으면 그 원인, 아니면 null 이다.
def rt_urgent_donor_lines($G; $res):
  if rt_ueff($G.windows.seven_day) + $G.sigma.seven_day + $res.seven_day > rt_urgent_donor_cap_bp then "seven-day-line"
  elif (rt_skip5($G.windows.five_hour) | not)
       and (rt_ueff($G.windows.five_hour) + $G.sigma.five_hour + $res.five_hour > rt_urgent_donor_five_bp) then "five-hour-line"
  else null end;
# 기증 그룹 술어. 첫 원인, 모두 통과하면 null 이다. 예약은 `rt_res` 와 같은 식이다.
def rt_urgent_donor_why($p; $a):
  rt_urgent_donor_gate($p; $a) as $g
  | if $g != null then $g
    else (try rt_res($p.c; $a.group) catch null) as $res
      | if $res == null then "reservation" else rt_urgent_donor_lines($p.groups[$a.group]; $res) end end;
# 선·창·예약 원인. 급한 재개가 이 원인으로 떨어지면 다른 계정을 고르고, 그 밖의 원인이면
# 급하지 않은 재개의 갈래로 흘러간다.
def rt_urgent_line_cause($why):
  any(("group-reserved", "usage-stale", "window", "reservation", "seven-day-line", "five-hour-line"); . == $why);
# 급한 기증 그룹 부여의 유지. 두 선을 뺀 술어를 통과하고, 그룹의 주간 실효 사용이 주간
# 경보선 미만이며, 5시간 창이 판정에 참여하면 5시간 실효 사용도 5시간 경보선 미만이고,
# 계정이 소진이 아닐 때다. 입장 선을 넘은 뒤에도 유지되지만 경보선에서 멈춘다.
def rt_urgent_hold_ok($p; $a):
  $a != null and (rt_urgent_donor_gate($p; $a) == null)
  and ($p.groups[$a.group] as $G
       | (rt_ueff($G.windows.seven_day) < rt_urgent_donor_alarm_bp)
         and (rt_skip5($G.windows.five_hour) or (rt_ueff($G.windows.five_hour) < rt_urgent_donor_alarm5_bp)))
  and ($a.class != "X");
# 부여 기록을 아는 유지. 기록이 `urgent_donor: true` 이고 그 계정이 지금도 기증 그룹
# 계정이면 급한 유지 조건만 본다. 그 밖은 `rt_hold_ok($a)` 그대로다.
def rt_hold_ok($p; $a; $o):
  if ($o.urgent_donor? == true) and $a != null and rt_urgent_donor_g($a) then rt_urgent_hold_ok($p; $a)
  else rt_hold_ok($a) end;
# 대여 그룹. 그 그룹의 리셋권은 사람의 것이라 리셋권 대기가 지명하지 않는다.
def rt_lend_g($p; $g): any(($p.lend_groups // [])[]; . == $g);
# 계정에 부여하는 입장 판정. 등록 행은 대여 검사를 함께 통과해야 들고, 대여 검사에서만
# 떨어졌으면 기다릴 시각이 없다.
def rt_lend_fail($adm):
  if $adm.admitted then $adm + {admitted: false, failed: ["lend"], ready_at: null} else $adm end;
# 발행 전용 행의 입장 판정. 비용·예약·`admitted_as` 는 `rt_admit_core` 의 것이고, 입장은
# 발행 예비분 술어만으로 정한다 — σ 와 FIFO 를 보지 않고 기다릴 시각도 없다. 예약은 임대
# 기록에 실려 같은 그룹의 다른 입장에 반영된다.
def rt_publish_admit($p; $a):
  rt_admit_core($p.c; $p.groups[$a.group]; $a.exhausted_until)
  + {admitted: ($a.publish.why == null), failed: (if $a.publish.why == null then [] else ["publish"] end), ready_at: null};
# 이관 판정에 드는 요청. 요청이 이관 가능을 싣고 고정에 출처가 있을 때만이다. 이 술어가
# 거짓인 요청의 판정은 이관과 무관하게 그대로다.
def rt_migok($p): $p.migratable == true and $p.pin_source != null;
# 고정 행의 종류. 런 지역 이관 기록에서 온 고정(이관 고정), 발행 전용 행, 대여 등록 행(발행
# 전용 표시가 결함인 행은 빼고), 그 밖이다.
def rt_pin_kind($p; $a):
  if rt_migok($p) and $p.pin_source == "run-record" then "migrated"
  elif $a.publish_row == true then "publish"
  elif $a.lend_enrolled == true and ($a.publish_defect != true) then "lend"
  else "other" end;
# 이관의 7일 창 술어. 그룹 7일 창의 실효 사용량이 발행 예비분 상한 이상이거나 7일 창이
# 소진됐을 때다. 창을 모르면 사용량이 숫자가 아니라 거짓이다.
def rt_mig7($G):
  (rt_ueff($G.windows.seven_day) as $u | ($u | type) == "number" and $u >= rt_publish_cap_bp)
  or ($G.windows.seven_day.state == "exhausted");
# 고정 계정이 이관을 받아야 하는가. 발행 행 고정은 예비분 상한, 또는 소진이면서 7일 창
# 술어일 때다. 이관 고정은 7일 창 술어일 때다. 그 밖의 고정은 이관하지 않는다.
def rt_mig_due($p):
  rt_av($p; $p.pin) as $a
  | if $a == null then false
    else $p.groups[$a.group] as $G
      | rt_pin_kind($p; $a) as $k
      | if $k == "publish" then ($a.publish.why == "reserve") or ($a.publish.why == "exhausted" and rt_mig7($G))
        elif $k == "migrated" then rt_mig7($G)
        else false end end;
# 이관 봉투와 PARK 에 싣는 원인. 발행 행 고정은 발행 예비분 술어의 원인, 이관 고정은 7일
# 창이 소진이면 `exhausted`, 상한에 닿았으면 `cap` 이다.
def rt_mig_why($p):
  rt_av($p; $p.pin) as $a
  | if rt_pin_kind($p; $a) == "migrated" then
      (if $p.groups[$a.group].windows.seven_day.state == "exhausted" then "exhausted" else "cap" end)
    else $a.publish.why end;
def rt_admit($p; $a):
  if $a.publish_row == true then rt_publish_admit($p; $a)
  else rt_admit_core($p.c; $p.groups[$a.group]; $a.exhausted_until) as $adm
    | if ($a.lend_enrolled == true) and (rt_lend_new_ok($a) | not) then rt_lend_fail($adm) else $adm end end;
# 대기 순위. 「누가 앞인가」를 묻는 코드는 이 세 함수만 쓴다. 대기 항목의 순위는 배열
# `[급함 자리, seq]` 이고, 급한 항목(`urgent: true`)의 첫 자리는 0, 나머지는 1 이다 — 급한
# 대기자는 급하지 않은 대기자 모두의 앞이고, 같은 급함 안에서는 `seq` 차례다. 요청자의
# 순위는 살아 있는 자기 대기 항목의 순위이되 요청이 급하면 첫 자리를 0 으로 본다. 그런
# 항목이 없는 새 요청은 급하면 `[0, infinite]`(급한 대기자 뒤, 급하지 않은 대기자 앞),
# 급하지 않으면 null(모든 대기자 뒤)이다. 앞선 대기 항목은 그룹 `$g` 의 살아 있는 대기
# 항목 가운데 요청자보다 순위가 작은 것이다 — `$p.items` 는 요청자 자기 계보의 항목을 이미
# 뺐다. 순위는 봉투에 싣지 않는다.
def rt_wait_rank($e): [(if $e.urgent == true then 0 else 1 end), $e.seq];
def rt_req_rank($p):
  $p.own as $o
  | if $o != null and $o.kind == "wait" and $o.live == true
    then [(if rt_urgent($p) or ($o.urgent == true) then 0 else 1 end), $o.seq]
    elif rt_urgent($p) then [0, infinite]
    else null end;
def rt_ahead($p; $g):
  rt_req_rank($p) as $r
  | [$p.items[] | select(.kind == "wait") | select(rt_group_of($p.orgs; .account) == $g)
     | select($r == null or (rt_wait_rank(.) < $r))];
# 앞선 대기자 몫을 얹은 그룹 보기. 계정 `$a` 의 그룹 σ 에 대기 항목 `$ah` 전원의 예약을
# 창별로 더한다. 종류 없는 항목은 부르는 쪽이 먼저 걸러야 하고, 셈 오류는 그대로 올라간다.
def rt_fifo_g2($p; $a; $ah):
  $p.groups[$a.group] as $G
  | [$ah[] | rt_res_of($p.c; .stage_kind; $a.group)] as $rs
  | $G + {sigma: (reduce rt_wins[] as $w ($G.sigma; .[$w] = (.[$w] + ([$rs[] | .[$w]] | add))))};
# FIFO 양보 판정. 후보 계정 `$a` 의 그룹에 앞선 대기 항목이 없으면 막지 않는다. 앞선 항목
# 가운데 스테이지 종류를 싣지 않은 것이 하나라도 있으면 그 몫을 셀 수 없으므로 여유와
# 상관없이 막는다. 모두 종류를 실었으면 그룹 σ 에 앞선 대기자 전원의 예약을 얹은 보기로
# 입장 판정을 다시 돌려, 앞 순번 몫까지 담을 여유가 없을 때만 막는다. 대여 등록 행은 같은
# 보기로 대여 검사도 다시 통과해야 한다. `count` 는 그대로다 — 대기 항목은 이미 세어져 있다.
# 셈이 오류를 내면 막는다: 셀 수 없는 몫을 0 으로 두지 않는다.
def rt_fifo_blocked($p; $a):
  rt_ahead($p; $a.group) as $ah
  | if ($ah | length) == 0 then false
    elif any($ah[]; ((.stage_kind | type) != "string") or (.stage_kind == "")) then true
    else
      try (
        rt_fifo_g2($p; $a; $ah) as $G2
        | (rt_admit_core($p.c; $G2; $a.exhausted_until).admitted | not)
          or (($a.lend_enrolled == true) and ($a.lend.res != null)
              and (rt_lend_why($p.c; $a.lend.dec; $a.lend.win; $G2; $a.lend.res) != null))
      ) catch true
    end;
# 급한 기증 그룹 풀의 FIFO 판정. 앞선 항목은 후보 그룹의 앞선 대기 항목과, 어느 그룹이든
# `urgent: true` 이고 요청자보다 순위가 앞선 대기 항목을 합친 것이다 — 한 필터로 고르므로
# 두 조건에 다 드는 항목도 한 번만 센다. 앞선 항목이 없으면 막지 않고, 종류 없는 항목이
# 있으면 막는다. 모두 종류를 실었으면 후보 그룹 σ 에 전원의 예약을 얹은 보기로 입장 판정과
# 두 선을 다시 돌려, 어느 하나라도 떨어지면 막는다. 셈 오류는 막는다.
def rt_urgent_fifo_blocked($p; $a):
  rt_req_rank($p) as $r
  | [$p.items[] | select(.kind == "wait")
     | select((rt_group_of($p.orgs; .account) == $a.group) or (.urgent == true))
     | select($r == null or (rt_wait_rank(.) < $r))] as $ah
  | if ($ah | length) == 0 then false
    elif any($ah[]; ((.stage_kind | type) != "string") or (.stage_kind == "")) then true
    else
      try (
        rt_fifo_g2($p; $a; $ah) as $G2
        | (rt_admit_core($p.c; $G2; $a.exhausted_until).admitted | not)
          or (rt_urgent_donor_lines($G2; rt_res($p.c; $a.group)) != null)
      ) catch true
    end;
def rt_observed($G):
  [$G.windows[] | select(.observed != null)]
  | if length == 2 then (min_by(.observed) | "\(.source // "none")@\(.observed)") else "none" end;
def rt_past_deadline($c; $until):
  ($c.deadline // null) as $d
  | (($d | type) == "object") and (($d.deadline_epoch | type) == "number") and (($d.expected_duration_s | type) == "number")
    and (($until | type) == "number") and ($until + $d.expected_duration_s > $d.deadline_epoch);
def rt_corrupt_path($p): [($p.c.leases.corrupt // [])[] | .path] | sort | .[0];
def rt_mv($path): "\($path) 를 확인하고 옮기십시오: mv '\($path)' '\($path).quarantine'";

def rt_env($e; $op; $rec): $e + {txn: {op: $op, record: $rec}};
def rt_park($reason; $recovery): {verdict: "PARK", reason: $reason, recovery: $recovery};
def rt_park_borrow_corrupt:
  rt_park("borrow-record-corrupt"; "cc-lane 차용 기록을 읽을 수 없다 — 파일을 지우거나 옮기지 말고 cc-lane 이 기록을 다시 쓰기를 기다리거나 cc-lane borrow status 로 확인한다");
# 계정과 막힌 원인을 싣는 PARK. 고정 요청의 PARK 가 쓴다. `ready_at` 은 싣지 않는다 —
# 드라이버가 PARK 의 그 칸을 대기 끝 시각처럼 읽지 않게 하려는 것이다.
def rt_park_aw($reason; $recovery; $acct; $why):
  {verdict: "PARK", reason: $reason, recovery: $recovery, account: $acct, why: $why};
# 봉투에 실을 고정 계정. 비어 있던 `fleet-lane` 기록(`-`)은 어느 계정도 아니다.
def rt_pin_acct($pin): if ($pin | type) != "string" or $pin == "" or $pin == "-" then null else $pin end;
# 레인에 고정된 요청이 라우팅되지 못하는 자리. 고정된 요청은 대여 검사 없이 좌석을 쓰지
# 않는다. `$invstate` 가 `valid` 면 인벤토리에 고정 계정이 없는 것이고, 그 밖은 인벤토리를
# 읽지 못한 것이다.
def rt_park_unrouted($pin; $invstate):
  (if ($pin | type) == "string" and $pin != "" then $pin else "-" end) as $id
  | rt_park_aw("lent-seat-unrouted";
      (if $invstate == "valid"
       then "고정 계정 \($id) 이 인벤토리에 없다 — 발행 전용 디렉터리를 cc-lane account add 로 등록하거나 claude-design 의 lane 을 고친다"
       else "고정 계정 \($id) 를 라우팅할 수 없다(인벤토리 무효) — cc-lane account check 로 인벤토리를 확인한다" end);
      rt_pin_acct($pin); null);
# 복구 안내에 덧붙일 리셋 시각. 판정이 아는 시각이 있을 때만 「(<에포크>)」다.
def rt_at($t): if ($t | type) == "number" then "(\($t))" else "" end;
# 그룹 창이 소진된 행이 다시 열릴 시각. `rt_admit_core` 의 소진 갈래와 같은 계산이다.
def rt_x_at($G; $ex):
  if $ex != null then $ex
  else ([$G.windows[] | select(.state == "exhausted") | .resets_at]
        | if length == 0 or any(.[]; type != "number") then null else max end) end;
# 발행 전용 행 고정의 PARK. `$a` 는 그 행의 보기, `$why` 는 막힌 원인이다.
def rt_park_publish($p; $a; $why):
  $p.groups[$a.group] as $G
  | $a.id as $id
  | rt_park_aw("pinned-publish-blocked";
      (if $why == "logged-out" then "발행 전용 계정 \($id) 의 로그인이 끊겼다 — 그 설정 디렉터리에서 claude /login 을 한다"
       elif $why == "reserve" then
         "발행 전용 계정 \($id) 의 주간 사용량이 발행 예비분 상한 98% 에 닿았다(\(rt_ueff($G.windows.seven_day) / 100 | floor)%) — 주간 리셋\(rt_at($G.windows.seven_day.resets_at)) 뒤 이 스테이지를 다시 파견한다"
       elif $why == "usage-row-missing" then "발행 전용 계정 \($id) 의 사용량 행이 아직 없다 — cc-lane 사용량 발행기가 한 번 돈 뒤 이 스테이지를 다시 파견한다"
       elif $why == "exhausted" then
         "발행 전용 계정 \($id) 의 사용량 창이 소진됐다(exhausted) — 창이 리셋된 뒤\(rt_at(rt_x_at($G; $a.exhausted_until))) 이 스테이지를 다시 파견한다"
       elif $why == "window-unknown" then "발행 전용 계정 \($id) 의 사용량 창을 읽을 수 없다(window-unknown) — cc-lane 사용량 발행과 트래커 관측을 확인한다"
       elif $why == "usage-stale" then "발행 전용 계정 \($id) 의 사용량 파일이 낡았다(usage-stale) — cc-lane 사용량 발행기와 트래커가 도는지 확인한다"
       else "발행 전용 계정 \($id) 의 사용량 행 설정 디렉터리가 인벤토리와 다르다(\($why)) — cc-lane account check 로 인벤토리를 확인한다" end);
      $id; $why);
# 대여 등록 행 고정의 PARK. `$why` 가 대여 검사의 사유인지, 로그인·디렉터리 문제인지,
# 입장 판정의 토큰인지로 안내가 갈린다. `$at` 은 입장 판정이 낸 끝 시각이다.
def rt_park_lend($id; $why; $at):
  rt_park_aw("pinned-lend-blocked";
    (if $why == "logged-out" or $why == "mismatch" then
       "고정 계정 \($id) 의 로그인이 끊겼거나 설정 디렉터리가 인벤토리와 다르다(\($why)) — 그 디렉터리에서 claude /login 을 하거나 cc-lane account check 로 인벤토리를 고친다"
     elif any(("exhausted", "room", "fifo", "unknown-concurrency", "five_hour", "seven_day", "cap"); . == $why) then
       "고정 계정 \($id) 의 입장 판정이 막혔다(\($why)) — 같은 그룹의 다른 임대·대기가 끝나거나 창이 리셋된 뒤\(rt_at($at)) 다시 파견한다"
     else
       "고정 계정 \($id) 의 대여 입장이 막혔다(\($why)) — 대여가 열리거나 같은 그룹의 다른 임대가 끝난 뒤 다시 파견하거나, 시각 발행이면 발행 전용 디렉터리를 등록해 claude-design 의 lane 을 그 행으로 바꾼다" end);
    $id; $why);
def rt_park_ineligible($id):
  rt_park_aw("pinned-lane-ineligible"; "고정 계정 \($id) 은 발행 전용 행도 대여 등록 행도 아니다 — claude-design 의 lane 이나 인벤토리를 고친다"; $id; null);
def rt_park_deadline($until):
  {verdict: "PARK", reason: "deadline", ready_at: $until, recovery: "마감 안에 끝낼 수 없다 — 이 런에서는 기동하지 않는다"};
# 대기 봉투의 `cost` 는 그 대기를 정한 입장 판정의 창별 비용이고, 그런 판정이 없는
# 대기(FIFO 양보·미상 동시성·후보 없음·거래 실패)는 null 이다.
def rt_wait_c($g; $acct; $until; $reason; $cost):
  {verdict: "WAIT", group: $g, account: $acct, until_epoch: $until, reason: $reason, cost: $cost};
def rt_wait($g; $acct; $until; $reason): rt_wait_c($g; $acct; $until; $reason; null);
# 예비 공급 대기. 오늘이면 마감 PARK 일 자리에서 누를 수 있는 리셋권이 있을 때, 같은
# 사유와 비용에 마감 없이 기다리고 어느 리셋권을 기다리는지 덧붙인다. 그룹을 단 다른
# 대기처럼 드라이버·게이트가 그 그룹의 FIFO 대기 항목을 넣으므로, 대기자가 사는 동안
# 같은 그룹의 새 스테이지는 그 대기자의 몫까지 담을 여유가 있을 때만 들어가고, 여유가
# 없거나 대기 항목이 종류를 싣지 않았으면 fifo-yield 로 양보한다. 의도된 동작이다 —
# 리셋권이 눌려 자리가 생기면 먼저 기다린 대기자가 그 자리를 받고, 끝내 눌리지 않으면
# 대기 루프가 마감 − 예상 소요에서 PARK 해 항목을 내린다.
def rt_wait_reserve($g; $acct; $reason; $cost; $pass):
  rt_wait_c($g; $acct; null; $reason; $cost)
  + {reserve: {group: $g, account: $acct, pass_id: $pass.id, kind: $pass.kind, expires_at_epoch: $pass.expires_at_epoch}};
def rt_seat_of($cfg; $basis; $b):
  {verdict: "GRANT", basis: $basis, account: null, config_dir: $cfg, group: null, reservation_bp: null,
   admitted_as: null, observed: null, lease_key: null, nonce: null, dormant: false}
  + rt_borrow_mark($cfg; $b);
def rt_seat($p; $basis): rt_seat_of($p.c.seat.config_dir; $basis; $p.c.borrow);
def rt_grant_lease($p; $o; $basis):
  {verdict: "GRANT", basis: $basis, account: $o.account, config_dir: $o.config_dir, group: rt_group_of($p.orgs; $o.account),
   reservation_bp: ($o.reservation_bp // null), admitted_as: ($o.admitted_as // null), observed: ($o.observed // null),
   lease_key: $p.okey, nonce: $o.nonce, dormant: false, cost: null};
def rt_grant_new($p; $a; $adm; $basis):
  {verdict: "GRANT", basis: $basis, account: $a.id, config_dir: $a.config_dir, group: $a.group,
   reservation_bp: $adm.reservation_bp, admitted_as: $adm.admitted_as, observed: rt_observed($p.groups[$a.group]),
   lease_key: $p.okey, nonce: ($p.c.fresh_nonce // null), dormant: false, cost: $adm.cost,
   order: (rt_phase($p.c) | {phase, phase_source, until_epoch, burst_length_s, burst_length_source}
           + {threshold_bp: null, ratio_source: null, tier: null, r7_bp: null, admitted: null,
              picked_by: null, load5_bp: null, affinity_account: null, affinity_hold_bp: null,
              ask_need_bp: null, ask_r7_bp: null, ask_fits: null, ask_avoided: null,
              pressure_bp_h: null, five_hour_state: null, five_hour_basis: null, five_hour_mismatch: null,
              reset_loss_bp: null, reset_loss_cands: null, reset_loss_rate: null})};
# 질문으로 멈출 수 있는 스테이지의 종류. 이 종류는 멈춘 뒤 같은 계정의 재부착으로만
# 답을 받는다. 문맥에 `config.ask` 가 있고 요청 종류가 이 목록에 있을 때만 새 기준이 켜진다.
def rt_ask_kinds: ["design", "audit", "split", "visual", "implement", "review", "lead-fix", "reconverge"];
def rt_ask_on($c):
  (($c.config.ask // null) != null)
  and ((($c.request.kind // "") | tostring) as $k | any(rt_ask_kinds[]; . == $k));
# 호스트 포화 중 보류하는 무거운 스테이지 종류. 검사를 띄우는 구현·리뷰·리드 수정이다.
def rt_host_kinds: ["implement", "review", "lead-fix"];
def rt_host_heavy($k): (($k // "") | tostring) as $s | any(rt_host_kinds[]; . == $s);
# 호스트 보류 단계. 계정 판정이 낸 봉투를 받아, 포화 문맥에서 아래가 모두 성립할 때만
# 그룹 없는 WAIT `host-saturated` 로 바꾸고 임대를 쓰지 않는다: 사건이 `first` 이고(재질의는
# 원래 사건으로 묻는다), 요청 종류가 무거운 종류이고, 답이 `txn.op` `write` 의 GRANT 이고,
# 요청 계보에 살아 있는 자기 부여가 없고(이어 쥐기는 통과), 다른 계보의 살아 있는 무거운
# 부여가 하나 이상 있다. 마지막 조건이 교착을 막는다 — 다른 무거운 스테이지가 도는 동안만
# 보류한다. `stage_kind` 가 없는 옛 기록은 무거운 부여로 세지 않는다. 계정 대기의 재질의가
# 이 보류로 바뀌면 대기 루프가 그 대기자의 그룹 FIFO 대기 항목을 내린다. 급한 요청은 보류
# 하지 않는다 — 맨 앞에서 봉투를 그대로 돌려준다.
def rt_host_hold($p):
  ($p.c.host // null) as $h
  | ($p.c.request.run_id) as $run
  | ($p.c.request.lineage) as $lin
  | if rt_urgent($p) then .
    elif (($h | type) != "object") or ($h.saturated != true) then .
    elif $p.c.request.event != "first" then .
    elif (rt_host_heavy($p.c.request.kind) | not) then .
    elif .verdict != "GRANT" or ((.txn.op? // null) != "write") then .
    elif $p.own != null and $p.own.kind == "grant" and $p.own.live == true then .
    elif ([($p.c.leases.items // [])[]
           | select(.kind == "grant" and .live == true and rt_host_heavy(.stage_kind)
                    and ((.run_id == $run and .lineage == $lin) | not))] | length) == 0 then .
    else rt_env({verdict: "WAIT", group: null, account: null, until_epoch: null, reason: "host-saturated", cost: null,
                 host: {ratio_permille: $h.ratio_permille, ncpu: $h.ncpu, sampled_at_epoch: $h.sampled_at_epoch}};
                "none"; null) end;
# 후보 하나가 재부착까지 버티는가. 기준은 `(1 + resume_n) × 이번 요청의 주간 예약` 이고,
# r7 은 쉼 단계 정렬과 같은 식이다 — 대여 행의 주간 창 끝은 그 행의 대여 상한, 주간
# 창을 모르면 null 이고 버티지 못한다.
def rt_ask_fit($c; $G; $a; $adm):
  ($c.config.ask.resume_n | if rt_isint and . >= 0 then . else error("config.ask") end) as $n
  | ((1 + $n) * $adm.reservation_bp.seven_day) as $need
  | $G.windows.seven_day as $x
  | (if $a.lend_enrolled == true then ($a.lend.dec.ceiling_bp // 0) else 10000 end) as $top
  | (if $x.state == "unknown" then null else $top - rt_ueff($x) - $G.sigma.seven_day end) as $r7
  | {need: $need, r7: $r7, fits: ($r7 != null and $r7 >= $need)};
# 새 기준이 피하게 한 계정. 고른 후보 `$s[0]` 보다 "새 기준이 없는 키" 가 엄격히 앞서고
# 버티지 못하는 후보의 id 를 정렬한다. 새 기준이 없는 키는 같은 키 함수를 새 두 자리를
# 0 으로, 유지를 오늘의 판정으로 되돌린 입력에 다시 부른 값이다.
def rt_ask_avoided($s; f):
  ($s[0] | . + {askk: [0, 0], aff: .aff0} | f) as $bk
  | [$s[] | select(.ask != null and .ask.fits == false)
     | select((. + {askk: [0, 0], aff: .aff0} | f) < $bk) | .a.id] | sort;
def rt_ask_order($on; $s; $avoided):
  if $on then {ask_need_bp: $s[0].ask.need, ask_r7_bp: $s[0].ask.r7, ask_fits: $s[0].ask.fits, ask_avoided: $avoided}
  else {} end;
# 새 단계 정렬의 키 배열과 그 자리 이름. 두 단계 모두 대여 층·U 부류 다음이 새 기준의
# 두 자리(`ask-headroom`), 그다음 리셋 손실의 세 자리 — 버려질 한도 W7 큰 순, 손실 표지
# (리셋 손실 L 이 0 보다 크면 0), 표지가 0 인 후보의 주간 리셋 압력 P 큰 순 — 이고, 그
# 뒤가 유지(유효한 직전 계정이고 그 그룹의 load5 가 문턱 아래면 0 — 5시간 창이 한도
# 없음인 그룹은 load5 와 문턱을 보지 않고 직전 계정이면 0), 분산(load5 작은 순), 주간 키,
# 붙든 계정, id 다. 쉼의 주간 키는 층과 r7 두 자리다. 리셋 손실을 유지 앞에 두는 것은
# 리셋 때 사라질 몫이 있는 계정을 새 부여가 붙듦을 깨고 먼저 쓰게 하려는 것이다 — 손실이
# 없는 계정끼리는 세 자리가 모두 같아(W7 0, 표지 1, 0) 그 뒤의 키가 순서를 정한다.
# 새 기준의 두 자리는 질문 가능 스테이지에서 재부착까지 버티지 못하는 후보를 뒤로
# 보낸다 — 버티면 [0, 0], 버티지 못하면 [1, -r7](주간 창 미상이면 [1, 0])이라 버티지
# 못하는 후보끼리는 r7 이 큰 순이다. 버틴다는 것은 r7 이 `(1 + resume_n) × 주간 예약`
# 이상이라는 뜻이다. 버티지 못하는 후보에서는 유지가 꺼진다(유지 키 1) — 그 계정에 다시
# 묶이지 않게 하려는 것이다. 기준이 꺼졌거나 질문 가능 종류가 아니면 두 자리는 모두
# [0, 0] 이고 유지는 오늘의 판정이라 순서는 오늘과 같다.
# `picked_by == "ask-headroom"` 은 앞 두 후보가 새 두 자리에서 갈렸다는 뜻일 뿐이라,
# 1등이 새 기준이 없어도 1등이었던 부여도 그렇게 적힌다. 새 기준이 결과를 바꿨는지는
# 봉투 `order` 의 `ask_avoided` 가 비어 있지 않은지로만 판정한다.
def rt_new_sticky($p): .a.id as $id | if any(($p.c.sticky // [])[]; . == $id) then 0 else 1 end;
# 주간 리셋 압력 P 와 리셋 손실 L 은 5시간 한도가 없는 그룹만 0 보다 크다. 손실 계정끼리는
# 유지 앞의 손실 자리에서 P 가 가른다. 손실이 없는 계정의 P 는 몰아 쓰기에서 유지 다음·분산
# 앞이고, 쉼에서는 주간 키(층·r7) 다음·붙든 계정 앞이다.
def rt_new_kb($p):
  [(if .a.lend_enrolled == true then 1 else 0 end), (if .a.class == "U" then 1 else 0 end), .askk[0], .askk[1],
   (0 - .w7), .lf, (0 - .lp), .aff, (0 - (.p7 // 0)), .load5,
   (0 - (if .a.lend_enrolled == true
         then ((.a.lend.dec.ceiling_bp // 0) - (rt_ueff($p.groups[.a.group].windows.seven_day) // 10000))
         else .a.remaining_bp end)),
   rt_new_sticky($p), .a.id];
def rt_new_kr($p):
  [(if .a.lend_enrolled == true then 1 else 0 end), (if .a.class == "U" then 1 else 0 end), .askk[0], .askk[1],
   (0 - .w7), .lf, (0 - .lp), .aff, .load5,
   .tier, (if .tier == 0 then .r7 elif .tier == 1 then (0 - .r7) else 0 end), (0 - (.p7 // 0)), rt_new_sticky($p), .a.id];
def rt_new_names_b: ["lend", "class", "ask-headroom", "ask-headroom", "w7", "reset-loss", "pressure", "affinity", "pressure", "spread", "weekly", "sticky", "id"];
def rt_new_names_r: ["lend", "class", "ask-headroom", "ask-headroom", "w7", "reset-loss", "pressure", "affinity", "spread", "weekly", "weekly", "pressure", "sticky", "id"];
# 봉투 `order` 의 리셋 손실 칸. 고른 후보의 L(한도 있는 그룹이면 null)과, 입회한 후보 가운데
# L 이 0 보다 큰 것의 계정 id 별 L(키는 계정 id 순, 없으면 빈 객체)이다. `reset_loss_rate` 는
# 손실을 센 후보(한도 없는 그룹이고 속도를 셀 수 있는 것)마다 그 계산에 쓴 속도의 출처와
# 시간당 bp 반올림이다(키는 계정 id 순, 없으면 빈 객체).
def rt_loss_order($s):
  {reset_loss_bp: $s[0].loss,
   reset_loss_cands: ([$s[] | select((.loss // 0) > 0) | {key: .a.id, value: .loss}] | sort_by(.key) | from_entries),
   reset_loss_rate: ([$s[] | select(.loss_rate != null)
                      | {key: .a.id, value: {source: .loss_rate.source, bp_h: ((.loss_rate.bp_s * 3600) | round)}}]
                     | sort_by(.key) | from_entries)};
# 고른 그룹의 5시간 창 상태, 판정 근거와 어긋남. 근거는 창의 `basis` 칸이다 — 발행 판정이
# 정한 창은 한도 있음이어도 `published` 이고, 발행 판정이 없는 창은 형태 추정이 한도
# 없음을 냈을 때만 근거가 있다. 어긋남은 발행 판정에 진 추정 판정이고 없으면 null 이다.
def rt_five_rec($G):
  ($G.windows.five_hour // null) as $x
  | {five_hour_state: ($x.state? // null), five_hour_basis: ($x.basis? // null), five_hour_mismatch: ($x.mismatch? // null)};
# 정렬 첫째와 둘째의 키 배열이 처음 갈리는 자리의 이름. 후보가 하나면 `only` 다.
def rt_picked_by($ks; $names):
  if ($ks | length) < 2 then "only"
  else $ks[0] as $x | $ks[1] as $y
    | ([range(0; $x | length) | select($x[.] != $y[.])] | .[0]) as $i
    | if $i == null then "id" else $names[$i] end end;
def rt_nextseq($p): ((([($p.c.leases.items // [])[] | .seq | select(type == "number")] | max) // 0) + 1);
def rt_rec_new($p; $e):
  {schema: $p.schema, kind: "grant", run_id: $p.c.request.run_id, lineage: $p.c.request.lineage, nonce: $e.nonce,
   seq: rt_nextseq($p), account: $e.account, config_dir: $e.config_dir, reservation_bp: $e.reservation_bp,
   admitted_as: $e.admitted_as, basis: $e.basis, observed: $e.observed, granted_at_epoch: $p.c.now,
   holders: ($p.c.request.holders // []), stage_kind: ($p.c.request.kind // null)}
  # 급한 기증 그룹 부여 표지. 봉투가 `urgent_donor: true` 일 때만 기록에 옮긴다.
  + (if $e.urgent_donor? == true then {urgent_donor: true} else {} end);
def rt_rec_hold($p):
  $p.own | del(.live, .path) | .holders = ((.holders + ($p.c.request.holders // [])) | unique_by(.pid));

def rt_waitpick($p; $b):
  ([$b[] | select((.ready | type) == "number")] | sort_by([.ready, .g]) | .[0]) as $m
  | (if $m != null then $m.ready else null end) as $until
  | (if $m != null then $m.g else ([$b[].g] | sort | .[0]) end) as $g
  | if rt_past_deadline($p.c; $until) then
      # 지명은 `$m` 과 다른 그룹일 수 있으므로 그룹과 비용을 지명된 항목에서 꺼낸다.
      ([$b[].g] | unique) as $gs
      | rt_pressed($p; $gs; rt_seen_in($p.c)) as $mem
      | ([$b[] | select(rt_lend_g($p; .g) | not) | (.) as $e | rt_pass_pick($p.c; $p.groups[$e.g]) as $pass | select($pass != null) | {e: $e, pass: $pass}]
         | sort_by([.pass.expires_at_epoch, .e.g]) | .[0]) as $n
      # 보유 리셋권이 없을 때만 눌린 리셋권을 같은 짝짓기로 지명한다.
      | (if rt_past_deadline($p.c; $p.c.now) then null
         elif $n != null then rt_wait_reserve($n.e.g; null; rt_wait_why($b; $n.e.g); $n.e.cost; $n.pass)
         else ([$b[] | select(rt_lend_g($p; .g) | not) | (.) as $e | rt_press_pick_pressed($p; $e.g; $mem) as $pass | select($pass != null) | {e: $e, pass: $pass}]
               | sort_by([.pass.expires_at_epoch, .e.g]) | .[0]) as $q
           | if $q == null then null
             else rt_wait_reserve($q.e.g; null; rt_wait_why($b; $q.e.g); $q.e.cost; $q.pass)
               | .reserve.pressed_at_epoch = $q.pass.pressed_at_epoch end
         end) as $w
      | if $w != null then rt_env($w + {reserve_seen: rt_seen_out($p; $gs; $mem)}; "none"; null)
        else rt_env(rt_park_deadline($until); "none"; null) end
    else rt_env(rt_wait_c($g; null; $until; rt_wait_why($b; $g); (if $m != null then $m.cost else null end)); "none"; null) end;

def rt_nocand($p; $pool):
  [$pool[] | {g: .a.group,
              why: (if .a.class == "X" or .adm.failed == ["exhausted"] then "x"
                    elif .adm.admitted and .fifo then "fifo"
                    elif .adm.failed == ["unknown-concurrency"] then "ucc"
                    else "room" end),
              ready: (if .adm.admitted then null else .adm.ready_at end), cost: .adm.cost}] as $b
  | if ($b | length) == 0 then rt_env(rt_wait(null; null; null; "no-room"); "none"; null)
    elif all($b[]; .why == "x") then rt_waitpick($p; $b)
    elif all($b[]; .why == "ucc") then rt_env(rt_wait(([$b[].g] | sort | .[0]); null; null; "unknown-concurrency"); "none"; null)
    elif any($b[]; .why == "fifo") then
      rt_env(rt_wait(([$b[] | select(.why == "fifo") | .g] | sort | .[0]); null; null; "fifo-yield"); "none"; null)
    else rt_waitpick($p; $b) end;

# 발행 행 고정이 7일 창 밖의 원인(5시간 창 소진이나 소진 해제 시각)으로만 소진됐을 때의
# 대기. 그 행 하나를 소진 항목으로 대기 지명에 넘겨, 다시 볼 시각을 입장 판정의 해제
# 시각으로 둔다 — 보통 요청이 소진으로 기다릴 때와 같은 계산이다.
def rt_pub_xwait($p; $a):
  rt_admit_core($p.c; $p.groups[$a.group]; $a.exhausted_until) as $adm
  | rt_waitpick($p; [{g: $a.group, why: "x", ready: $adm.ready_at, cost: $adm.cost}]);

# 이관 후보가 아닌 계정의 첫 원인. 후보 없음 PARK 의 복구 줄이 계정마다 싣는다.
def rt_mig_reject($p; $a):
  $p.groups[$a.group] as $G
  | if $a.unattended != "enabled" then "unattended-off"
    elif $a.group_reserved and ($a.reserved_by_borrow != true) then "group-reserved"
    elif $a.login_bad then "logged-out"
    elif $a.mismatch then "mismatch"
    elif ($a.borrowed // null) != null then "borrowed"
    elif ($p.fresh | not) then "usage-stale"
    elif $G.windows.seven_day.state == "unknown" then "window-unknown"
    elif (rt_ueff($G.windows.seven_day) as $u | (($u | type) == "number") and $u < rt_publish_cap_bp) | not then "seven-day-cap"
    else null end;
# 이관을 받을 후보가 하나도 없는 PARK. 계정은 원 고정 계정, `why` 는 이관 원인이다. 복구
# 줄에 원 계정 그룹의 7일 창 리셋 시각과 후보가 아닌 계정마다의 원인을 싣는다.
def rt_park_no_successor($p; $from; $why):
  rt_av($p; $from) as $f
  | (if $f != null then $p.groups[$f.group].windows.seven_day.resets_at else null end) as $at
  | ([$p.accounts[] | select(.id != $from) | (.) as $a | "\($a.id)(\(rt_mig_reject($p; $a) // "admit"))"] | join(", ")) as $rs
  | rt_park_aw("pinned-publish-no-successor";
      "고정 계정 \($from) 의 주간 사용량이 막혀(\($why)) 이관할 무인 계정이 없다 — 원 계정의 주간 리셋\(rt_at($at)) 뒤 다시 파견하거나 무인 계정을 늘린다. 후보가 아닌 계정: \(if $rs == "" then "없음" else $rs end)";
      $from; $why);
# 이관 후보 풀. 후보는 `$from` 이 아니고 `rt_mig_reject` 가 비는 계정이며, 항목마다 입장
# 판정과 FIFO 차단 여부를 싣는다.
def rt_mig_pool($p; $from):
  [$p.accounts[] | select(.id != $from) | select(rt_mig_reject($p; .) == null)
   | (.) as $a | {a: $a, adm: rt_admit($p; $a), fifo: rt_fifo_blocked($p; $a)}];
# 이관을 받을 최선의 계정 하나. 후보 풀 가운데 입장을 통과하고 FIFO 에 막히지 않은 계정을
# 7일 창 실효 사용량이 작은 순(같으면 id 순)으로 정렬한 첫 `{a, adm}` 이고, 없으면 null 이다.
def rt_mig_best_of($p; $pool):
  ([$pool[] | select(.adm.admitted and (.fifo | not))]
   | sort_by([rt_ueff($p.groups[.a.group].windows.seven_day), .a.id]) | .[0])
  | if . == null then null else {a: .a, adm: .adm} end;
def rt_mig_best($p; $from): rt_mig_best_of($p; rt_mig_pool($p; $from));
# 이관 선택. 후보는 현재 고정 계정이 아니고, 무인 입장 정책을 통과하고, 사용량이 신선하고,
# 7일 창을 알고, 그 실효 사용량이 발행 예비분 상한 아래인 계정이다. 입장 통과는 후보
# 조건이 아니다. 후보가 없으면 PARK, 후보 가운데 입장을 통과하고 FIFO 에 막히지 않은
# 계정이 있으면 7일 창 실효 사용량이 가장 작은(같으면 id 순) 계정의 GRANT, 그런 계정이
# 없으면 고정 없는 풀이 입장 실패로 기다릴 때와 같은 WAIT 다. GRANT 의 근거는 부른
# 갈래의 것이고, 재개면 새 세션으로 띄우라는 `fresh` 를 싣는다. 후보 풀은 이 함수가 스스로
# 계산해 후보 0개의 PARK 와 `rt_nocand` 에 쓰고, 최선 하나를 고르는 일만 `rt_mig_best_of`
# 에 맡긴다.
def rt_mig_pick($p; $from; $why; $basis; $fresh):
  rt_mig_pool($p; $from) as $pool
  | if ($pool | length) == 0 then rt_env(rt_park_no_successor($p; $from; $why); "none"; null)
    else rt_mig_best_of($p; $pool) as $b
      | if $b == null then rt_nocand($p; $pool)
        else (rt_grant_new($p; $b.a; $b.adm; $basis) + {migrated: {from: $from, to: $b.a.id, why: $why}}
              + (if $fresh then {fresh: true} else {} end)) as $e
          | rt_env($e; "write"; rt_rec_new($p; $e)) end end;
# 정책 검사에 걸린 이관 고정의 PARK. 계정과 원인을 밝힌다.
def rt_park_mig_policy($id; $why):
  rt_park_aw("pinned-lane-ineligible";
    "이관된 고정 계정 \($id) 이 무인 입장 정책에 맞지 않는다(\($why)) — cc-lane 에서 그 계정의 무인 사용·그룹 예약·설정 디렉터리를 확인하거나 계보를 새로 시작한다";
    $id; $why);
# 이관 고정의 보통 입장. 이관 조건이면 이관 선택이고, 아니면 고정 계정 하나를 정책 검사
# 뒤 보통 무인 계정과 같은 입장 규칙(`rt_admit`, FIFO 미차단)으로 판정한다. 로그인 끊김은
# 재개와 같은 문면의 PARK, 디렉터리 불일치·무인 켜짐 아님·차용 때문만이 아닌 그룹 예약은
# 원인을 밝힌 PARK, 차용 표지가 있으면(차용 때문에만 생긴 그룹 예약 포함) 기다린다. 입장에서
# 떨어지면 고정 없는 풀과 같은 꼴의 WAIT 다. 고정 요청의 풀 계산과 대여 행 PARK 는 타지
# 않는다. 차용 대기만 계정을 싣는다 — 그 그룹의 `pinned-borrowed` 에 기증자 계정(고정
# 계정이 기증자면 그 자신, 기증자 묶음의 다른 계정이면 차용 기록의 기증자)을 실어 원장과
# 좌석이 차용 때문에 기다린다는 것과 기증자를 읽는다. 그 밖의 WAIT 는 계정 없는 풀 사유다.
# `resume-bound-*` 사유는 쓰지 않는다 — 대기 행 작성기가 그 사유에 재개 구속과 같은 계정을
# 요구하는데, 새 기동에는 구속이 없고 재개의 구속은 고정 계정과 다른 계정일 수 있다.
def rt_mig_admit($p; $basis; $fresh):
  rt_av($p; $p.pin) as $a
  | if rt_mig7($p.groups[$a.group]) then rt_mig_pick($p; $a.id; rt_mig_why($p); $basis; $fresh)
    elif $a.login_bad then
      rt_env(rt_park("resume-logged-out"; "묶인 계정의 로그인이 끊겼다 — 그 설정 디렉터리에서 claude /login 을 한다"); "none"; null)
    elif $a.mismatch then rt_env(rt_park_mig_policy($a.id; "mismatch"); "none"; null)
    elif $a.unattended != "enabled" then rt_env(rt_park_mig_policy($a.id; "unattended-off"); "none"; null)
    elif $a.group_reserved and ($a.reserved_by_borrow != true) then rt_env(rt_park_mig_policy($a.id; "group-reserved"); "none"; null)
    elif ($a.borrowed // null) != null then
      rt_env(rt_wait_c($a.group; (if $a.borrowed == "donor" then $a.id else $p.c.borrow.donor.id end); null; "pinned-borrowed"; null); "none"; null)
    else rt_admit($p; $a) as $adm
      | rt_fifo_blocked($p; $a) as $fifo
      | if $adm.admitted and ($fifo | not) then
          (rt_grant_new($p; $a; $adm; $basis) + (if $fresh then {fresh: true} else {} end)) as $e
          | rt_env($e; "write"; rt_rec_new($p; $e))
        else rt_nocand($p; [{a: $a, adm: $adm, fifo: $fifo}]) end end;

# 고정 없는 재개의 소진 이관을 찾아도 되는가. 대여 좌석 고정과 이관 고정이 아니고, 요청에
# `no_migrate: true` 가 없어야 한다 — 게이트는 새 세션의 프롬프트를 만들 수 없는 기동에
# 그 칸을 싣는다.
def rt_resume_mig_on($p; $mp):
  $p.pin == null and ($mp | not) and ($p.c.request.no_migrate != true);
# 묶인 계정 `$from` 이 소진된 재개를 다른 계정의 새 세션으로 옮기는 GRANT. 받을 계정은
# 이관 선택과 같은 규칙으로 고르고, 없으면 null 이라 부른 쪽이 지금의 식을 그대로 낸다.
# 급한 요청은 첫 이관 풀에 받을 계정이 없으면 묶인 계정을 뺀 기증 그룹 풀(기증 그룹 술어
# 통과, 입장 판정, 급한 FIFO 판정)에서 같은 정렬로 고르고, 그 부여에 `urgent_donor: true`
# 를 싣는다.
def rt_urgent_mig_pool($p; $from):
  [$p.accounts[] | select(.id != $from) | select(rt_urgent_donor_why($p; .) == null)
   | (.) as $a | {a: $a, adm: rt_admit($p; $a), fifo: rt_urgent_fifo_blocked($p; $a)}];
def rt_resume_mig($p; $from):
  rt_mig_best($p; $from) as $b0
  | (if $b0 == null and rt_urgent($p) then
       (rt_mig_best_of($p; rt_urgent_mig_pool($p; $from)) | if . == null then null else . + {urgent_donor: true} end)
     else $b0 end) as $b
  | if $b == null then null
    else (rt_grant_new($p; $b.a; $b.adm; "resume-migrated")
          + {migrated: {from: $from, to: $b.a.id, why: "resume-bound-exhausted"}, fresh: true}
          + (if $b.urgent_donor == true then {urgent_donor: true} else {} end)) as $e
      | rt_env($e; "write"; rt_rec_new($p; $e)) end;
# 급한 재개가 묶인 기증 그룹 계정을 떠날 곳. 이관이 허용되면 이관 GRANT 를 찾고, 없으면
# 첫 이관 풀의 후보 없음 판정을 불러 그 대기의 그룹·기다릴 시각을 쓰되 사유는 `$why`,
# 계정은 묶인 계정 `$from` 으로 바꾼다 — PARK 는 그대로, 예비 공급 표지도 그대로 둔다.
# 이관이 허용되지 않거나 첫 이관 풀이 비면 null 이라, 부른 쪽이 급하지 않은 요청과 같은
# 판정으로 돌아간다.
def rt_urgent_resume_away($p; $mp; $from; $why):
  if rt_resume_mig_on($p; $mp) | not then null
  else rt_resume_mig($p; $from) as $m
    | if $m != null then $m
      else rt_mig_pool($p; $from) as $pool
        | if ($pool | length) == 0 then null
          else rt_nocand($p; $pool) | if .verdict == "WAIT" then .reason = $why | .account = $from else . end end
      end
  end;
# 살아 있는 부여가 없는 급한 재개의 묶인 계정 판정. 묶인 기증 그룹 계정이 기증 그룹 술어를
# 통과하고 입장하면 `urgent_donor: true` 의 `resume-bound` 부여다. 입장에서 떨어지거나
# 선·창·예약 원인으로 술어에서 떨어지면 떠날 곳을 찾는다 — 사유는 소진만으로 막혔으면
# `resume-bound-exhausted`, 아니면 `resume-bound-no-room` 이다. 그 밖의 원인이거나 떠날 곳이
# 없으면 null 이라 급하지 않은 요청과 같은 재개 사다리로 흘러간다.
def rt_urgent_resume_bound($p; $mp; $a):
  rt_urgent_donor_why($p; $a) as $why
  | if $why == null then
      rt_admit($p; $a) as $adm
      | if $adm.admitted then
          (rt_grant_new($p; $a; $adm; "resume-bound") + {urgent_donor: true}) as $e
          | rt_env($e; "write"; rt_rec_new($p; $e))
        else rt_urgent_resume_away($p; $mp; $a.id;
               (if $adm.failed == ["exhausted"] then "resume-bound-exhausted" else "resume-bound-no-room" end)) end
    elif rt_urgent_line_cause($why) then
      ($p.groups[$a.group].windows | [.[] | .state]) as $st
      | rt_urgent_resume_away($p; $mp; $a.id;
          (if $why == "window" and any($st[]; . == "exhausted") and (any($st[]; . == "unknown") | not)
           then "resume-bound-exhausted" else "resume-bound-no-room" end))
    else null end;
# 재개. 이관 고정은 살아 있는 임대가 고정 계정에 있을 때만 그 임대를 잇는다. 임대가 다른
# 계정에 있거나 살아 있지 않으면 고정 계정을 이관 고정의 보통 입장(`rt_mig_admit`)으로
# 판정하고, 묶인 계정이 고정 계정과 다르면 그 GRANT 는 새 세션(`fresh`)이다 — 묶인 세션은
# 다른 설정 디렉터리에 있다.
def rt_resume($p):
  $p.own as $o
  | (rt_migok($p) and $p.pin_source == "run-record") as $mp
  | if $o != null and $o.kind == "grant" and $o.live == true and (($mp and $o.account != $p.pin) | not) then
      rt_av($p; $o.account) as $a
      | $p.groups[rt_group_of($p.orgs; $o.account)] as $G
      | (if $a != null then $a.class else rt_class_of($G; null) end) as $cls
      | if $p.pin != null and $o.account != $p.pin then
          rt_env(rt_park("resume-bound-ineligible"; "대여 좌석에 고정된 런의 재개가 다른 계정에 묶여 있다 — 계보를 새로 시작한다"); "none"; null)
        # 급한 기증 그룹 부여(기록 `urgent_donor: true`)는 고정이 없고 묶인 계정이 아직 기증
        # 그룹 계정일 때, 소진이거나 급한 유지에서 떨어지면 묶인 계정을 떠날 곳을 찾는다.
        # 없으면 계정이 묶인 계정인 그룹 없는 대기다 — 소진은 그 그룹 입장 판정이 낸 시각까지,
        # 유지 탈락은 시각 없이 기다린다. 소진이 아닌 로그인 끊김은 아래 PARK 가 먼저다.
        elif ($o.urgent_donor? == true) and $p.pin == null and $a != null and rt_urgent_donor_g($a)
             and ($cls == "X" or (($a.login_bad | not) and (rt_urgent_hold_ok($p; $a) | not))) then
          ($cls == "X") as $x
          | rt_admit_core($p.c; $G; ($a.exhausted_until? // null)) as $adm
          | (if $x then "resume-bound-exhausted" else "resume-bound-no-room" end) as $why
          | rt_urgent_resume_away($p; $mp; $o.account; $why)
            // rt_env(rt_wait_c(null; $o.account; (if $x then $adm.ready_at else null end); $why;
                                (if $x then $adm.cost else null end)); "none"; null)
        # 발행 전용 행이 소진됐으면 기다리지 않는다. 대여 등록 행은 다시 열릴 시각을 알 때만
        # 기다리고, 모르면 계정과 원인을 밝혀 PARK 한다.
        elif $cls == "X" and ($a.publish_row? == true) then
          rt_env(rt_park_publish($p; $a; "exhausted"); "none"; null)
        elif $cls == "X" then
          rt_admit_core($p.c; $G; ($a.exhausted_until? // null)) as $adm
          | if ($a.lend_enrolled? == true) and $adm.ready_at == null then
              rt_env(rt_park_lend($o.account; "exhausted"; null); "none"; null)
            else
              # 고정 없는 재개는 기다리기 전에 다른 계정의 새 세션으로 옮길 곳을 찾는다.
              # 대여 등록 행은 반납·재개 계약에 묶여 있어 옮기지 않는다.
              (if rt_resume_mig_on($p; $mp) and ($a.lend_enrolled? != true) then rt_resume_mig($p; $o.account)
               else null end) as $m
              | if $m != null then $m
                else rt_env(rt_wait_c($G.group; $o.account; $adm.ready_at; "resume-bound-exhausted"; $adm.cost); "none"; null) end
            end
        elif $a != null and $a.login_bad then
          rt_env(rt_park("resume-logged-out"; "묶인 계정의 로그인이 끊겼다 — 그 설정 디렉터리에서 claude /login 을 한다"); "none"; null)
        else rt_env(rt_grant_lease($p; $o; "resume-bound"); "hold"; rt_rec_hold($p)) end
    else
      (if $o != null and $o.kind == "grant" and $o.live == true then $o.account else $p.c.request.bound_account end) as $b0
      | (if $mp then $p.pin else $b0 end) as $b
      | ($mp and $b0 != $p.pin) as $fr
      | if (($b0 | type) != "string") or $b0 == "" then
          rt_env(rt_park("resume-unbound"; "재개할 세션의 계정 기록이 없다 — 계보를 새로 시작한다"); "none"; null)
        else rt_av($p; $b) as $a
          | if $a == null then
              rt_env(rt_park("resume-bound-unknown-account"; "묶인 계정이 인벤토리에 없다 — cc-lane account check"); "none"; null)
            elif $p.pin != null and $b != $p.pin then
              rt_env(rt_park("resume-bound-ineligible"; "대여 좌석에 고정된 런의 재개가 다른 계정에 묶여 있다 — 계보를 새로 시작한다"); "none"; null)
            # 이관 고정은 손상 검사 뒤 7일 창 술어에 걸리면 정책 검사보다 먼저 이관 선택이고,
            # 그 GRANT 는 언제나 새 세션이다. 걸리지 않으면 새 기동과 같은 정책 검사·입장
            # 규칙·FIFO 로 판정한다 — 아래의 재개 정책 사다리는 타지 않는다.
            elif $mp then
              (if $p.table_corrupt then rt_env(rt_park("lease-table-corrupt"; rt_mv(rt_corrupt_path($p))); "none"; null)
               elif $p.borrow_corrupt then rt_env(rt_park_borrow_corrupt; "none"; null)
               elif rt_mig7($p.groups[$a.group]) then rt_mig_pick($p; $a.id; rt_mig_why($p); "resume-bound"; true)
               else rt_mig_admit($p; "resume-bound"; $fr) end)
            elif ($a.lend_enrolled == true) and ($a.lend.ok != true) then
              rt_env(rt_park("resume-bound-ineligible"; "묶인 계정의 대여 닫힘(\($a.lend.why)) — 대여가 다시 열린 뒤 같은 세그먼트를 다시 파견하거나 계보를 새로 시작한다"); "none"; null)
            # 발행 전용 행에 묶인 재개는 새 기동과 같은 발행 예비분 규칙으로 입장한다. 무인
            # 사용 대상이 아니라는 아래 갈래보다 앞이라, 로그인·임대 표·차용 기록 검사를 여기서
            # 스스로 되풀이한다.
            elif $a.publish_row == true then
              (if $a.login_bad then
                 rt_env(rt_park("resume-logged-out"; "묶인 계정의 로그인이 끊겼다 — 그 설정 디렉터리에서 claude /login 을 한다"); "none"; null)
               elif $p.table_corrupt then
                 rt_env(rt_park("lease-table-corrupt"; rt_mv(rt_corrupt_path($p))); "none"; null)
               elif $p.borrow_corrupt then rt_env(rt_park_borrow_corrupt; "none"; null)
               elif $a.publish.why == null then
                 rt_grant_new($p; $a; rt_publish_admit($p; $a); "resume-bound") as $e | rt_env($e; "write"; rt_rec_new($p; $e))
               elif rt_migok($p) and rt_mig_due($p) then rt_mig_pick($p; $a.id; $a.publish.why; "resume-bound"; true)
               elif rt_migok($p) and $a.publish.why == "exhausted" then rt_pub_xwait($p; $a)
               else rt_env(rt_park_publish($p; $a; $a.publish.why); "none"; null) end)
            # 급한 재개는 묶인 계정이 공유 차용 중인 기증 그룹 계정이면 아래 차용 대기·부적격
            # 갈래보다 먼저 기증 그룹 판정을 받는다. 그 판정이 null 이면 아래로 흘러간다.
            elif rt_urgent($p) and ($mp | not) and rt_urgent_donor_g($a) and rt_urgent_share($p)
                 and ($p.table_corrupt | not) and ($p.borrow_corrupt | not)
                 and (rt_urgent_resume_bound($p; $mp; $a) != null) then
              rt_urgent_resume_bound($p; $mp; $a)
            # 무인 사용에서 빠진 이유가 cc 레인의 차용뿐이면 사람을 부르지 않고 기다린다.
            # 그룹 대표의 대기 기록이 cc-lane 의 체인을 부르고, 차용이 끝나면 다음 질의에서
            # `borrowed` 가 떨어져 재개가 부여된다. 로그인·임대 표·차용 기록이 깨진 상태는
            # 사람이 풀어야 하므로 이 갈래에 들지 않고 아래의 PARK 로 간다. 레인 행이 기증자
            # 조직에 들어와 생긴 그룹 예약도 차용으로 보고, 레인 아닌 예약 행이 섞인 그룹은
            # 아래의 PARK 로 간다.
            elif ($a.lend_enrolled != true) and ($a.unattended == "enabled")
                 and (($a.group_reserved and ($a.reserved_by_borrow != true)) | not)
                 and ($a.mismatch | not) and (($a.borrowed // null) != null)
                 and ($a.login_bad | not) and ($p.table_corrupt | not) and ($p.borrow_corrupt | not) then
              rt_env(rt_wait_c($a.group; $a.id; null; "resume-bound-borrowed"; null); "none"; null)
            elif (($a.lend_enrolled != true)
                  and (($a.unattended != "enabled") or $a.group_reserved or (($a.borrowed // null) != null)))
                 or $a.mismatch then
              rt_env(rt_park("resume-bound-ineligible"; "묶인 계정이 무인 사용 대상이 아니다 — 계정 정책을 확인하거나 계보를 새로 시작한다"); "none"; null)
            elif $a.login_bad then
              rt_env(rt_park("resume-logged-out"; "묶인 계정의 로그인이 끊겼다 — 그 설정 디렉터리에서 claude /login 을 한다"); "none"; null)
            elif $p.table_corrupt then
              rt_env(rt_park("lease-table-corrupt"; rt_mv(rt_corrupt_path($p))); "none"; null)
            elif $p.borrow_corrupt then rt_env(rt_park_borrow_corrupt; "none"; null)
            else rt_admit($p; $a) as $adm
              | (if $adm.failed == ["exhausted"] then "resume-bound-exhausted" else "resume-bound-no-room" end) as $why
              # 소진으로 떨어진 고정 없는 재개는 마감 경과 갈래보다 앞에서 옮길 곳을 찾는다.
              | (if ($adm.admitted | not) and $adm.failed == ["exhausted"] and ($a.lend_enrolled != true)
                    and rt_resume_mig_on($p; $mp)
                 then rt_resume_mig($p; $a.id) else null end) as $m
              | if $adm.admitted then
                  rt_grant_new($p; $a; $adm; "resume-bound") as $e
                  | rt_env($e; "write"; rt_rec_new($p; $e))
                elif $m != null then $m
                elif rt_past_deadline($p.c; $adm.ready_at) then
                  [$a.group] as $gs
                  | rt_pressed($p; $gs; rt_seen_in($p.c)) as $mem
                  | (if rt_lend_g($p; $a.group) then null else rt_pass_pick($p.c; $p.groups[$a.group]) end) as $pass
                  | (if rt_past_deadline($p.c; $p.c.now) or rt_lend_g($p; $a.group) then null
                     elif $pass != null then rt_wait_reserve($a.group; $a.id; $why; $adm.cost; $pass)
                     else rt_press_pick_pressed($p; $a.group; $mem) as $q
                       | if $q == null then null
                         else rt_wait_reserve($a.group; $a.id; $why; $adm.cost; $q) | .reserve.pressed_at_epoch = $q.pressed_at_epoch end
                     end) as $w
                  | if $w != null then rt_env($w + {reserve_seen: rt_seen_out($p; $gs; $mem)}; "none"; null)
                    else rt_env(rt_park_deadline($adm.ready_at); "none"; null) end
                # 대여 등록 행에 묶인 재개가 끝 시각 없이 막히면 기다리지 않는다.
                elif ($a.lend_enrolled == true) and $adm.ready_at == null then
                  rt_env(rt_park_lend($a.id; ($adm.failed[0] // "room"); null); "none"; null)
                else rt_env(rt_wait_c($a.group; $a.id; $adm.ready_at; $why; $adm.cost); "none"; null)
                end
            end
        end
    end;

# 대여 등록 행 고정이 후보를 얻지 못한 원인의 PARK. `$e` 는 그 행의 풀 항목이다. 대여
# 검사의 사유, 로그인·디렉터리, 입장 판정, FIFO 순으로 첫 원인을 싣는다.
def rt_lend_block($e):
  $e.a as $a
  | (if $a.lend.ok != true then ($a.lend.why // "lend")
     elif $a.login_bad then "logged-out"
     elif $a.mismatch then "mismatch"
     elif ($e.adm.admitted | not) then
       (if $e.adm.failed == ["exhausted"] then "exhausted"
        elif $e.adm.failed == ["unknown-concurrency"] then "unknown-concurrency"
        else "room" end)
     else "fifo" end) as $why
  | rt_park_lend($a.id; $why; (if $e.adm.admitted then null else $e.adm.ready_at end));
# 고정 없는 풀의 후보 정렬. 입장을 통과하고 FIFO 에 막히지 않은 후보 `$cands` 를 받아
# 보강·정렬·`order` 계산을 거친 부여 봉투를 낸다. 첫 풀과 급한 요청의 두 번째 풀이 함께
# 쓴다 — 첫 풀의 봉투 바이트는 이 정의로 옮기기 전과 같다.
def rt_new_pick($p; $cands; $basis):
  # 대여 층이 두 단계 모두에서 맨 앞 키라 대여 행은 언제나 맨 뒤다. 그 행의 남은 양은 상한까지다.
  rt_phase($p.c) as $ph
  # 유지. 직전 계정 H 는 문맥의 기록이 같은 런의 것이고, 그 계정이 이 런의 live
  # 임대에 있거나 기록 시각이 TTL 안일 때만이다. 설정에 유지 칸이 없으면 끈다.
  | ($p.c.config.affinity // null) as $ac
  | ($p.c.affinity // null) as $f
  | (if $ac == null then null
     elif ($f | type) == "object" and $f.run_id == $p.c.request.run_id and (($f.account | type) == "string")
          and (any(($p.c.sticky // [])[]; . == $f.account)
               or ((($f.at_epoch | type) == "number") and (($p.c.now - $f.at_epoch) <= $ac.ttl_s)))
     then $f.account else null end) as $H
  | (if $ac == null then null else ((($p.c.config.cap_bp // 10000) * $ac.hold_pct / 100) | round) end) as $Taff
  # 분산. load5 는 그룹의 5시간 사용(창이 풀렸으면 0)에 그 그룹 live 임대의 5시간
  # 예약 합을 더한 지역값이다 — r7 처럼 `rt_aview` 와 그룹 보기에는 싣지 않는다.
  # 새 기준. 켜지지 않았으면 `rt_ask_fit` 을 부르지 않는다 — 설정 오류가 질문 가능
  # 종류의 요청에서만 나게 하려는 것이다. `aff0` 은 오늘의 유지 판정이다.
  | rt_ask_on($p.c) as $askon
  | [$cands[] | $p.groups[.a.group] as $G | $G.windows.five_hour as $x
       | (if $x == null or rt_ueff($x) == null then 10000 else rt_ueff($x) + ($G.sigma.five_hour // 0) end) as $l5
       | (($x.state? // null) == "unlimited") as $unl
       | (if $unl then (if $H != null and .a.id == $H then 0 else 1 end)
          elif $H != null and .a.id == $H and $l5 < $Taff then 0 else 1 end) as $aff0
       | (if .a.lend_enrolled == true then (.a.lend.dec.ceiling_bp // 0) else 10000 end) as $top
       | (if $unl then rt_p7($p.c; $G; $top) else 0 end) as $p7
       # 리셋 손실. 한도 있는 그룹의 리셋 손실은 W7 이라 L 을 세지 않는다(null).
       | (if $unl then rt_loss7($p.c; $G; $top) else null end) as $loss
       | (if $unl then rt_rate7($p.c; $G) else null end) as $lr
       | (if ($loss // 0) > 0 then 0 else 1 end) as $lf
       | (if $askon then rt_ask_fit($p.c; $G; .a; .adm) else null end) as $ask
       | ($ask != null and ($ask.fits | not)) as $short
       | . + {load5: $l5, aff0: $aff0, p7: $p7, loss: $loss, loss_rate: $lr, lf: $lf, lp: (if $lf == 0 then $p7 else 0 end), ask: $ask,
              askk: (if $short then [1, (if $ask.r7 == null then 0 else 0 - $ask.r7 end)] else [0, 0] end),
              aff: (if $short then 1 else $aff0 end)}] as $cands
  | (if $ph.phase == "burst" then
       ($cands | sort_by(rt_new_kb($p))) as $s
       | {best: $s[0],
          order: ({picked_by: rt_picked_by([$s[0:2][] | rt_new_kb($p)]; rt_new_names_b),
                   load5_bp: $s[0].load5, affinity_account: $H, affinity_hold_bp: $Taff,
                   pressure_bp_h: $s[0].p7}
                  + rt_loss_order($s)
                  + rt_five_rec($p.groups[$s[0].a.group])
                  + rt_ask_order($askon; $s; (if $askon then rt_ask_avoided($s; rt_new_kb($p)) else null end)))}
     else
       # 쉼: 주간 여유 r7 이 문턱 T 아래인 계정을 작은 순으로 먼저 쓰고, 문턱 위는 큰
       # 순으로 그 뒤에 둔다. 주간 창을 모르는 계정은 층 2 이고 r7 을 세지 않는다.
       # r7 은 여기서만 쓰는 지역값이다 — `rt_aview` 는 fleet.sh 도 보는 보기다.
       # 대여 행의 7일 창 끝은 10000 이 아니라 그 행의 대여 상한이다 — 상한 위는 사람 몫이다.
       rt_rest_rho($p.c) as $rho
       | (($rho.v * $p.c.config.cap_bp * $ph.burst_length_s / 18000) | round) as $T
       | [$cands[] | $p.groups[.a.group] as $G | $G.windows.seven_day as $x
           | (if .a.lend_enrolled == true then (.a.lend.dec.ceiling_bp // 0) else 10000 end) as $top
           | (if $x.state == "unknown" then null else $top - rt_ueff($x) - $G.sigma.seven_day end) as $r7
           | . + {r7: $r7, tier: (if $r7 == null then 2 elif $r7 < $T then 0 else 1 end)}] as $rc
       | ($rc | sort_by(rt_new_kr($p))) as $s
       | $s[0] as $b
       | {best: $b,
          order: ({threshold_bp: $T, ratio_source: $rho.source, tier: (["below", "above", "unknown"][$b.tier]),
                   r7_bp: $b.r7,
                   admitted: {below: ([$rc[] | select(.tier == 0)] | length),
                              above: ([$rc[] | select(.tier == 1)] | length),
                              unknown: ([$rc[] | select(.tier == 2)] | length)},
                   picked_by: rt_picked_by([$s[0:2][] | rt_new_kr($p)]; rt_new_names_r),
                   load5_bp: $b.load5, affinity_account: $H, affinity_hold_bp: $Taff,
                   pressure_bp_h: $b.p7}
                  + rt_loss_order($s)
                  + rt_five_rec($p.groups[$b.a.group])
                  + rt_ask_order($askon; $s; (if $askon then rt_ask_avoided($s; rt_new_kr($p)) else null end)))}
     end) as $pick
  | (rt_grant_new($p; $pick.best.a; $pick.best.adm; $basis) | .order += $pick.order);
def rt_new($p; $basis0; $excl):
  $p.own as $o
  | (if $p.c.request.after_wait == true then "after-wait" else $basis0 end) as $basis
  | (($p.c.request.event == "first") and $o != null and ($o.kind == "grant") and ($o.live == true)
     and rt_hold_ok($p; rt_av($p; $o.account); $o) and ($p.pin == null or $o.account == $p.pin)) as $idem
  | if $idem and ($p.c.request.nonce == $o.nonce) then
      rt_env(rt_grant_lease($p; $o; $o.basis); "hold"; rt_rec_hold($p))
    elif $p.table_corrupt then rt_env(rt_park("lease-table-corrupt"; rt_mv(rt_corrupt_path($p))); "none"; null)
    elif $idem then rt_env(rt_grant_lease($p; $o; $o.basis); "write"; rt_rec_hold($p))
    elif $p.borrow_corrupt then rt_env(rt_park_borrow_corrupt; "none"; null)
    elif $p.pin != null and (any($p.accounts[]; .id == $p.pin) | not) then rt_env(rt_park_unrouted($p.pin; "valid"); "none"; null)
    # 고정 행은 그 종류의 규칙으로만 입장하고, 막히면 기다리지 않고 계정과 원인을 밝혀
    # PARK 한다. 발행 전용 행은 발행 예비분 술어만 보고 FIFO 를 보지 않는다. 이관 판정에
    # 드는 요청은 7일 창 술어에 걸리면 이관 선택으로 가고, 7일 창 밖의 소진은 기다린다.
    elif $p.pin != null and rt_pin_kind($p; rt_av($p; $p.pin)) == "publish" then
      rt_av($p; $p.pin) as $a
      | if $a.publish.why == null then
          rt_grant_new($p; $a; rt_publish_admit($p; $a); $basis) as $e | rt_env($e; "write"; rt_rec_new($p; $e))
        elif rt_migok($p) and rt_mig_due($p) then rt_mig_pick($p; $a.id; $a.publish.why; $basis; false)
        elif rt_migok($p) and $a.publish.why == "exhausted" then rt_pub_xwait($p; $a)
        else rt_env(rt_park_publish($p; $a; $a.publish.why); "none"; null) end
    # 이관 고정은 `other` 의 PARK 로 떨어지지 않고 보통 무인 계정의 입장 규칙을 따른다.
    elif $p.pin != null and rt_pin_kind($p; rt_av($p; $p.pin)) == "migrated" then rt_mig_admit($p; $basis; false)
    elif $p.pin != null and rt_pin_kind($p; rt_av($p; $p.pin)) == "other" then rt_env(rt_park_ineligible($p.pin); "none"; null)
    else
      # 대여 등록 행에 고정된 요청은 고정 계정 하나만, 대여 검사로만 입장한다. u 계정으로
      # 대체되지 않고, 후보가 없으면 그 행의 원인을 밝혀 PARK 한다. 한도 뒤 재배정의 제외
      # 계정은 고정 계정에 적용하지 않는다 — 옮겨 갈 다른 계정이 없다. W7 이 쓰는 그룹별
      # 실측 합 비율은 표본을 한 번만 파싱한 표에서 찾는다.
      (try rt_rho_groups($p.c) catch {}) as $rg
      | [$p.accounts[]
        | select(if $p.pin != null then .id == $p.pin else rt_policy_ok(.) or rt_lend_new_ok(.) end)
        | select($p.pin != null or .id != $excl) | (.) as $a
        | (if $p.pin != null and (rt_lend_new_ok($a) | not) then rt_lend_fail(rt_admit_core($p.c; $p.groups[$a.group]; $a.exhausted_until))
           else rt_admit($p; $a) end) as $adm
        | {a: $a, adm: $adm, fifo: rt_fifo_blocked($p; $a),
           w7: ($p.groups[$a.group] as $G
                | rt_w7m($p.c; $G; rt_m7r($p.c; $G; $adm.cost; rt_rho_pick($rg; $p.c; $G.group))))}] as $pool
      | [$pool[] | select(.adm.admitted and (.fifo | not))] as $cands
      | if ($cands | length) > 0 then
          rt_new_pick($p; $cands; $basis) as $e
          | rt_env($e; "write"; rt_rec_new($p; $e))
        elif $p.shift and $p.pin == null then rt_env(rt_seat($p; "shift-seat-fallback"); "none"; null)
        elif $p.pin != null then rt_env(rt_lend_block($pool[0]); "none"; null)
        # 급한 요청은 첫 풀이 비면 차용 중인 기증 그룹의 두 번째 풀을 본다. 후보는 제외
        # 계정이 아니고 기증 그룹 술어를 통과한 계정이며, 입장 판정과 급한 FIFO 판정을 거친다.
        # 통과 후보가 있으면 첫 풀과 같은 정렬로 고른 부여에 `urgent_donor: true` 를 싣는다.
        # 입장은 통과했으나 FIFO 로만 막힌 후보가 있으면 그룹 없는 FIFO 양보 대기, 없으면
        # 첫 풀(대여 등록 행 제외)의 후보 없음 판정 그대로다.
        elif rt_urgent($p) then
          [$p.accounts[] | select(.id != $excl) | select(rt_urgent_donor_why($p; .) == null) | (.) as $a
           | rt_admit($p; $a) as $adm
           | {a: $a, adm: $adm, fifo: rt_urgent_fifo_blocked($p; $a),
              w7: ($p.groups[$a.group] as $G
                   | rt_w7m($p.c; $G; rt_m7r($p.c; $G; $adm.cost; rt_rho_pick($rg; $p.c; $G.group))))}] as $pool2
          | [$pool2[] | select(.adm.admitted and (.fifo | not))] as $cands2
          | if ($cands2 | length) > 0 then
              (rt_new_pick($p; $cands2; $basis) + {urgent_donor: true}) as $e
              | rt_env($e; "write"; rt_rec_new($p; $e))
            elif any($pool2[]; .adm.admitted and .fifo) then rt_env(rt_wait(null; null; null; "fifo-yield"); "none"; null)
            else rt_nocand($p; [$pool[] | select(.a.lend_enrolled != true)]) end
        else rt_nocand($p; [$pool[] | select(.a.lend_enrolled != true)]) end
    end;

def rt_retry($p):
  $p.own as $o
  | (if $o != null and $o.kind == "grant" then rt_av($p; $o.account) else null end) as $a
  | ($p.pin == null or ($o != null and $o.account == $p.pin)) as $onpin
  | if $o != null and $o.kind == "grant" and $o.live == true and rt_hold_ok($p; $a; $o) and $onpin then
      rt_env(rt_grant_lease($p; $o; "sticky"); "hold"; rt_rec_hold($p))
    # 이관 판정에 드는 요청의 고정 계정이 이관 조건이면 재입회하지 않고 새 입장으로 넘겨
    # 이관 판정을 받게 한다. 살아 있는 임대의 유지는 위 갈래 그대로다.
    elif $o != null and $o.kind == "grant" and ($o.live != true) and rt_new_ok($a) and $onpin and ($p.table_corrupt | not)
         and ($p.borrow_corrupt | not)
         and ((rt_migok($p) and rt_mig_due($p)) | not)
         and (rt_admit($p; $a) | .admitted) then
      # 질문 가능 스테이지인데 그 계정이 재부착까지 버티지 못하면 새 정렬로 넘긴다. 새
      # 정렬이 그 계정을 벗어나지 못하면 — GRANT 가 아니거나 같은 계정을 고르면 — 그
      # 결과를 버리고 같은 계정의 `sticky` 로 돌아온다. 이 넘김은 위의 재입회 조건이 모두
      # 참일 때만이라, 그 조건이 거짓인 재시도는 아래 `else` 의 결과를 그대로 낸다.
      rt_admit($p; $a) as $adm
      | (if rt_ask_on($p.c) and (rt_ask_fit($p.c; $p.groups[$a.group]; $a; $adm) | .fits | not) then
           rt_new($p; "reassigned-no-room"; null)
           | if .verdict == "GRANT" and .account != $a.id then . else null end
         else null end) as $moved
      | if $moved != null then $moved
        else rt_grant_new($p; $a; $adm; "sticky") as $e | rt_env($e; "write"; rt_rec_new($p; $e)) end
    else rt_new($p; "reassigned-no-room"; null) end;

def rt_prev($p):
  ((if $p.own != null and $p.own.kind == "grant" then $p.own.account else null end) // $p.c.request.bound_account) // null;

def rt_decide($schema):
  rt_need_cap
  | if ((.request.run_id | type) != "string") or .request.run_id == "" or (.request.run_id | startswith("."))
       or ((.request.lineage | type) != "string") or .request.lineage == "" then error("request.key") else . end
  | rt_cost_apply
  | rt_prep($schema) as $p
  | $p.c as $c
  # 레인에 고정된 요청(`pin`)은 좌석 대체를 쓰지 않는다 — 그 자리는 밑의 WAIT·PARK 다.
  | (if $p.pin != null and $c.inventory.state != "valid" then rt_env(rt_park_unrouted($p.pin; $c.inventory.state); "none"; null)
     elif $c.inventory.state == "corrupt" then rt_env(rt_park("inventory-corrupt"; "cc-lane account check"); "none"; null)
     elif $c.inventory.state != "valid" then rt_env(rt_seat($p; "single-seat"); "none"; null)
     elif $p.own_corrupt != null then
       (if $p.shift and $p.pin == null then rt_env(rt_seat($p; "shift-seat-fallback"); "none"; null)
        else rt_env(rt_park("own-lease-corrupt"; rt_mv($p.own_corrupt)); "none"; null) end)
     elif $c.request.event == "resume" then rt_resume($p)
     elif $c.request.event == "crash-retry" or $c.request.event == "hollow-retry" then rt_retry($p)
     elif $c.request.event == "first" then rt_new($p; "first"; null)
     elif $c.request.event == "limit-reclaim" or $c.request.event == "first-reject" then
       rt_new($p; "reassigned-after-limit"; rt_prev($p))
     else error("request.event") end)
  # 호스트 보류는 계정 판정 뒤, 교대 좌석 대체 앞의 마지막 단계다. 교대는 무거운 종류가
  # 아니라 이 단계를 지난다.
  | rt_host_hold($p)
  | (if $p.shift and $p.pin == null and ((.verdict == "WAIT") or ((.verdict == "PARK") and (.reason != "inventory-corrupt")))
     then rt_env(rt_seat($p; "shift-seat-fallback"); "none"; null) else . end)
  # 고정 요청의 PARK 는 어느 갈래에서 나든 고정 계정을 싣는다. 이미 계정을 정한 봉투는
  # 그대로이고, 기존 이유의 원인은 reason 이 말하므로 `why` 는 null 이다.
  | (if $p.pin != null and .verdict == "PARK" and (has("account") | not)
     then . + {account: rt_pin_acct($p.pin), why: null} else . end)
  | (if (($c.leases.stale_corrupt // []) | length) > 0 then . + {stale_corrupt: $c.leases.stale_corrupt} else . end)
  # 급한 요청의 봉투만 `urgent: true` 를 싣는다. 급하지 않은 봉투의 바이트는 그대로다.
  | (if rt_urgent($p) then . + {urgent: true} else . end);

def rt_revalidate($schema; $rec):
  (.request = ((.request // {}) + {run_id: $rec.run_id, lineage: $rec.lineage, bound_account: $rec.account}))
  | rt_prep($schema) as $p
  | $p.groups[rt_group_of($p.orgs; $rec.account)] as $G
  | rt_av($p; $rec.account) as $a
  # 발행 전용 행의 기록은 σ 를 보는 일반 창 검사를 쓰지 않는다. 새로 놓는 쓰기는 창이
  # 미상·소진이 아니고 7일 창이 발행 예비분 상한 아래인지를 보고, 이어 가는 쓰기는 유지가
  # 본 것 밖을 다시 보지 않는다.
  | if ($a.publish_row? == true) then
      (if $rec.nonce == $p.c.fresh_nonce
       then all($G.windows[]; .state != "unknown" and .state != "exhausted")
            and (rt_ueff($G.windows.seven_day) < rt_publish_cap_bp)
       else true end)
    # 새로 놓는 급한 기증 그룹 부여는 잠금 아래 다시 읽은 σ 와 그 기록의 예약으로 두 선을
    # 다시 본다. 미상·소진 창은 통과시키지 않고, 5시간 창이 판정에 참여하지 않으면 보지 않는다.
    elif ($rec.urgent_donor? == true) and ($rec.nonce == $p.c.fresh_nonce) then
      all($G.windows[]; .state != "unknown" and .state != "exhausted")
      and (rt_urgent_donor_lines($G; ($rec.reservation_bp // {}) | {seven_day: (.seven_day // 0), five_hour: (.five_hour // 0)}) == null)
    else
      (if any($G.windows[]; .state == "unknown") then $G.count == 0
       else all(rt_wins[]; (.) as $w | rt_skip5($G.windows[$w]) or ((rt_ueff($G.windows[$w]) + $G.sigma[$w] + ($rec.reservation_bp[$w] // 0)) <= 10000)) end)
      # 새로 놓는 대여 쓰기는 다시 읽은 σ 와 그 기록의 예약으로 H3·H4 를, 지금 시각으로
      # H1 을 다시 본다. 사용량 문서는 다시 읽지 않는다. 이어 가는 쓰기는 보지 않는다.
      and (if ($a.lend_enrolled? == true) and ($rec.nonce == $p.c.fresh_nonce)
           then rt_lend_why($p.c; $a.lend.dec; $a.lend.win; $G; ($rec.reservation_bp // null)) == null
           else true end)
    end;

# 급한 기증 그룹 부여 기록(`urgent_donor: true`)의 거래 실패는 그 기증 그룹의 FIFO 대기
# 항목을 만들지 않도록 그룹 없는 `lease-contention` 대기를 낸다. 급한 요청의 봉투는
# 결정 봉투처럼 `urgent: true` 를 싣는다.
def rt_txn_fallback($reason; $rec):
  {c: ., pin: (if ((.seat.lane? // null) | type) == "string" and .seat.lane != "" then .seat.lane else null end)} as $p
  | (if .request.kind == "shift" and ((.seat.lane? // null) == null) then rt_seat_of(.seat.config_dir; "shift-seat-fallback"; .borrow)
     elif $reason == "borrow-record-corrupt" then
       rt_park_borrow_corrupt
       + (if ((.seat.lane? // null) | type) == "string" and .seat.lane != "" then {account: rt_pin_acct(.seat.lane), why: null} else {} end)
     elif $rec != null and ($rec.urgent_donor? == true) then rt_wait(null; null; null; "lease-contention")
     else rt_orgs(.) as $o
       | rt_wait((if $rec != null then rt_group_of($o; $rec.account) else null end); null; null; $reason) end)
  | (if rt_urgent($p) then . + {urgent: true} else . end);

# 대기 항목. `$kind` 는 대기하는 스테이지의 종류이고, 비어 있지 않은 문자열이 아니면
# `stage_kind` 가 null 이다. 같은 키의 대기 항목이 있으면 그 `seq` 를 지키고 종류는 이번
# 값으로 쓴다. `$urgent` 가 참일 때만 항목에 `urgent: true` 를 싣는다 — 급한 대기 항목은
# 대기 순위에서 급하지 않은 항목 모두의 앞이다. 열 인자 꼴은 급하지 않은 항목이다.
def rt_wait_record($leases; $run; $lin; $acct; $dir; $nonce; $now; $holders; $schema; $kind; $urgent):
  ([$leases.items[] | select(.run_id == $run and .lineage == $lin)] | .[0]) as $own
  | if $own != null and $own.kind == "grant" then error("grant-held")
    else {schema: $schema, kind: "wait", run_id: $run, lineage: $lin, nonce: $nonce,
          seq: (if $own != null and ($own.seq | rt_isint) then $own.seq
                else ((([$leases.items[] | .seq | select(type == "number")] | max) // 0) + 1) end),
          account: $acct, config_dir: $dir, granted_at_epoch: $now, holders: $holders,
          stage_kind: (if ($kind | type) == "string" and $kind != "" then $kind else null end)}
      + (if $urgent == true then {urgent: true} else {} end) end;
def rt_wait_record($leases; $run; $lin; $acct; $dir; $nonce; $now; $holders; $schema; $kind):
  rt_wait_record($leases; $run; $lin; $acct; $dir; $nonce; $now; $holders; $schema; $kind; false);

# 관측 줄의 그룹 항목. 결정과 같은 문맥(잠금 아래 다시 읽은 표를 끼운 것)에서 모든
# 그룹의 W7 과 주간 창 값을 그룹 순으로 늘어놓는다. 비용은 그 그룹에 대한 입장
# 판정이 쓰는 값이다. 항목 끝에는 W7 이 쓴 M7 의 재료 `m7`, 그 `k_ppm` 으로 셈한 ρ7,
# 그룹 5시간 창의 상태를 싣는다. 실측 합 비율은 표본을 한 번만 파싱한 그룹별 표에서
# 찾고, W7 은 이미 센 M7 을 다시 세지 않는다.
def rt_observe($schema):
  rt_need_cap | rt_cost_apply | rt_prep($schema) as $p
  | (try rt_rho_groups($p.c) catch {}) as $rg
  | [$p.groups[]] | sort_by(.group)
  | map((.) as $G | $G.windows.seven_day as $x
        | rt_admit_core($p.c; $G; null).cost as $cost
        | rt_m7r($p.c; $G; $cost; rt_rho_pick($rg; $p.c; $G.group)) as $m
        | {group: $G.group,
           w7_bp: rt_w7m($p.c; $G; $m),
           u7_bp: (if $x.state == "known" then $x.u_bp else null end),
           sigma7_bp: $G.sigma.seven_day,
           resets_at: ($x.resets_at // null),
           rho7_bp_d: rt_rho7_bp_d($p.c; $m),
           m7: $m,
           five_hour_state: ($G.windows.five_hour.state? // null)});
def rt_observe_line($schema; $oschema; $env; $op):
  (.request // {}) as $r
  | {schema: $oschema, at: .now, run_id: ($r.run_id // null), lineage: ($r.lineage // null),
     event: ($r.event // null), kind: ($r.kind // null), verdict: $env.verdict,
     basis: (if $env.verdict == "GRANT" then ($env.basis // null) else null end), op: $op,
     account: ($env.account // null), group: ($env.group // null), groups: rt_observe($schema)};
# 정리. 입력은 로그의 원문 줄이다. 스키마가 다르거나 깨진 줄과 `$cut` 보다 오래된 줄을
# 지우고, 남은 줄을 끝(최신)부터 개행을 포함한 바이트 합이 `$max` 안에 드는 만큼 남긴다.
def rt_observe_prune($oschema; $cut; $max):
  [inputs | (.) as $raw | (fromjson? // null) as $o
    | select((($o | type) == "object") and ($o.schema == $oschema) and (($o.at | type) == "number") and ($o.at >= $cut))
    | $raw]
  | (map(utf8bytelength + 1)) as $ls
  | (reduce range(($ls | length) - 1; -1; -1) as $i ({s: 0, k: ($ls | length)};
       if (.k == $i + 1) and (.s + $ls[$i] <= $max) then {s: (.s + $ls[$i]), k: $i} else . end)) as $r
  | .[$r.k:][];
JQ
}

# ---------------------------------------------------------------------------
# 순수 코어. 표준 입력의 문맥 하나 → 표준 출력. jq 가 실패하면(필수 설정 결측,
# 형이 틀린 필드) 입력 계약 위반으로 rc 2 다 — 닫힌 쪽이다. 5시간 상한
# `config.cap_bp` 가 없거나 정수가 아닌 것도 여기에 든다. 상한을 끈 채 부여하는
# 쪽으로 열리지 않는다.
# ---------------------------------------------------------------------------
route_lineage_of() {
  # route_lineage_of <dispatch-id> — 끝의 `.retry` 를 모두 뗀 계보 id.
  local d="${1:-}"
  while :; do
    case "$d" in
      *.retry) d=${d%.retry} ;;
      *) break ;;
    esac
  done
  printf '%s\n' "$d"
}

route_classify() {
  jq -c --arg schema "$ROUTE_LEASE_SCHEMA" "$(route__jq_lib)"' rt_classify($schema)' || return 2
}

route_admit() {
  jq -c --arg schema "$ROUTE_LEASE_SCHEMA" "$(route__jq_lib)"' rt_admit_all($schema)' || return 2
}

route_decide() {
  # 봉투 옆의 `txn` 은 임대 거래가 할 일(`none`/`hold`/`write`)과 쓸 기록이다.
  # 거래는 그것을 떼고 봉투만 낸다.
  jq -c --arg schema "$ROUTE_LEASE_SCHEMA" "$(route__jq_lib)"' rt_decide($schema)' || return 2
}

route__enc() {
  jq -rn --arg s "${1:-}" "$(route__jq_lib)"' $s | rt_enc'
}

route__dec() {
  # 인코딩 결과에는 날 `%` 와 날 백슬래시가 없으므로 `%XX` 를 `\xXX` 로 바꿔
  # `printf '%b'` 에 넘기면 바이트가 그대로 돌아온다.
  local s="${1:-}"
  s=${s//\%/\\x}
  printf '%b' "$s"
}

route__key() {
  # route__key <run_id> <lineage> — 임대 파일 이름의 키. `run_id` 가 비었거나 `.`
  # 로 시작하면 거부한다 — 점 파일이 되어 셸 글롭에서 사라진다.
  case "${1:-}" in
    ''|.*) return 2 ;;
  esac
  [ -n "${2:-}" ] || return 2
  jq -rn --arg r "$1" --arg l "$2" "$(route__jq_lib)"' rt_key($r; $l)'
}

# ---------------------------------------------------------------------------
# 입력 판독.
# ---------------------------------------------------------------------------
route_inventory_check() {
  # route_inventory_check <file> — rc 0 유효 / 1 깨짐(사유는 표준 오류) / 2 부재.
  # `lane_record_read` 의 세 값과 같은 순서다. `config_dir` 는 정규화하지 않는다 —
  # 끝 슬래시도 깨짐이다. 다시 쓰면 같은 디렉터리를 두 문자열로 부르게 된다.
  # 대여 등록 키의 결함은 연성이다 — rc 0 그대로 표준 오류에 한 줄만 쓴다.
  local f="${1:-}" why soft
  if [ -z "$f" ] || [ ! -e "$f" ]; then return 2; fi
  why=$(jq -r -s --arg schema "$ROUTE_INVENTORY_SCHEMA" --arg pfx "${HOME:-}/.claude-" \
        "$(route__jq_lib)"' rt_inventory_why($schema; $pfx)' "$f" 2>/dev/null) || why="parse"
  if [ "$why" = "ok" ]; then
    soft=$(jq -r -s "$(route__jq_lib)"' rt_lending_why' "$f" 2>/dev/null) || soft="ok"
    if [ -n "$soft" ] && [ "$soft" != "ok" ]; then
      printf '[route] 인벤토리 연성 결함: %s (%s)\n' "$f" "$soft" >&2
    fi
    return 0
  fi
  printf '[route] 인벤토리가 깨졌다: %s (%s)\n' "$f" "${why:-parse}" >&2
  return 1
}

route_usage_read() {
  # route_usage_read <file> <now> — 사용량 파일의 정규형. 부재·깨짐·다른 스키마는
  # 모든 계정이 미지라는 뜻이고 라우팅을 끄지 않는다. 파일 층에서 낡았으면 창 값을
  # 빼되 식별 필드는 남긴다 — 조직과 디렉터리는 나이를 먹지 않는다. `status` 는
  # 읽지 않는다.
  local f="${1:-}" now="${2:-}" out
  case "$now" in
    ''|*[!0-9]*) return 2 ;;
  esac
  if [ -z "$f" ] || [ ! -e "$f" ]; then
    printf '%s\n' '{"state":"absent"}'
    return 0
  fi
  out=$(jq -c -s --argjson now "$now" --argjson factor "$ROUTE_FILE_STALE_FACTOR" --arg schema "$ROUTE_USAGE_SCHEMA" \
        "$(route__jq_lib)"' rt_usage_read($now; $factor; $schema)' "$f" 2>/dev/null) || out='{"state":"corrupt"}'
  [ -n "$out" ] || out='{"state":"corrupt"}'
  if [ "$(printf '%s' "$out" | jq -r '(.fresh == false) and any((.accounts // [])[]; (.login | type) == "string" and .login != "ok")')" = "true" ]; then
    route__warn "사용량 파일이 낡아 로그인 상태를 ok 로 읽는다: ${f}"
  fi
  printf '%s\n' "$out"
}

route__borrow_path() {
  # route__borrow_path — cc-lane 차용 기록의 절대 경로. 기준은 비어 있지 않은
  # `XDG_STATE_HOME`, 아니면 비어 있지 않은 `HOME` 의 `.local/state` 다. 기준이 절대
  # 경로가 아니거나 둘 다 비면 출력 없이 rc 1 이다 — 조합 전에 검사해야 빈 `HOME` 이
  # `/.local/state` 로 통과하지 않는다. cc-lane 도 빈 값을 미설정으로 보고 상대 경로를
  # 거부한다. 이 경로를 쓰는 자리는 모두 이 함수 하나를 쓴다.
  local base
  if [ -n "${XDG_STATE_HOME:-}" ]; then
    base="$XDG_STATE_HOME"
  elif [ -n "${HOME:-}" ]; then
    base="$HOME"
  else
    return 1
  fi
  case "$base" in
    /*) ;;
    *) return 1 ;;
  esac
  if [ -z "${XDG_STATE_HOME:-}" ]; then base="$base/.local/state"; fi
  printf '%s\n' "$base/cc-lane/borrow.json"
}

route_borrow_read() {
  # route_borrow_read <file> — 차용 기록의 정규형 한 줄: absent·none·corrupt, 또는
  # 차용 중 세 상태의 `{state, lane_config_dir, donor: {id, config_dir}}`. 인자가
  # 없으면 rc 2, 그 밖에는 rc 0 이고 아무것도 만들지 않으며 표준 오류에 쓰지 않는다.
  # 첫 일치가 이긴다. 심링크·일반 파일이 아닌 것(디렉터리·FIFO)은 jq 로 열지 않고
  # 손상이다. 부재는 가장 가까운 존재하는 상위가 검색 가능한 디렉터리일 때만이다 —
  # 검색할 수 없는 상위 아래의 파일도 `-e` 가 거짓이라, 존재 검사 하나로는 열린 쪽으로
  # 실패한다. jq 는 읽기 실패에서도 표준 출력에 `[]` 를 내므로 rc 로 가른다. `none`
  # 기록의 `donor` 는 보지 않는다.
  local f p out
  [ $# -ge 1 ] || return 2
  f="$1"
  case "$f" in
    /*) ;;
    *) printf '%s\n' '{"state":"corrupt"}'; return 0 ;;
  esac
  if [ -L "$f" ]; then
    printf '%s\n' '{"state":"corrupt"}'
    return 0
  fi
  if [ -e "$f" ]; then
    if [ ! -f "$f" ]; then
      printf '%s\n' '{"state":"corrupt"}'
      return 0
    fi
  else
    p="$f"
    while :; do
      p="${p%/*}"
      [ -n "$p" ] || p=/
      if [ -e "$p" ] || [ -L "$p" ] || [ "$p" = / ]; then break; fi
    done
    if [ -d "$p" ] && [ -x "$p" ]; then
      printf '%s\n' '{"state":"absent"}'
    else
      printf '%s\n' '{"state":"corrupt"}'
    fi
    return 0
  fi
  out=$(jq -c -s --arg schema "$ROUTE_BORROW_SCHEMA" "$(route__jq_lib)"' rt_borrow_read($schema)' "$f" 2>/dev/null) \
    || out='{"state":"corrupt"}'
  [ -n "$out" ] || out='{"state":"corrupt"}'
  printf '%s\n' "$out"
}

route__borrow_now() {
  # route__borrow_now — 지금 이 셸의 상태 루트에서 읽은 차용 기록. 경로를 유도할 수
  # 없으면 손상이다.
  local f
  if f=$(route__borrow_path); then
    route_borrow_read "$f"
  else
    printf '%s\n' '{"state":"corrupt"}'
  fi
}

route__borrow_read_main() {
  # borrow-read [<file>] — `{"state":S,"donor":<id|null>}` 한 줄과 rc 0. 인자가
  # 없으면 `route__borrow_path` 의 경로를 읽는다. `donor` 는 차용 중 세 상태에서만
  # 기증자 id 다.
  local r
  if [ $# -gt 1 ]; then
    printf '%s\n' 'usage: route.sh borrow-read [<file>]' >&2
    return 2
  fi
  if [ $# -eq 1 ]; then
    r=$(route_borrow_read "$1") || return 2
  else
    r=$(route__borrow_now) || return 2
  fi
  printf '%s' "$r" | jq -c "$(route__jq_lib)"' {state: .state, donor: (if rt_borrowing then .donor.id else null end)}'
}

route__phase_path() {
  # route__phase_path — cc-lane 운용 단계 기록의 절대 경로. 기준을 고르는 규칙은
  # `route__borrow_path` 와 같다. 기준이 절대 경로가 아니거나 둘 다 비면 출력 없이
  # rc 1 이다.
  local base
  if [ -n "${XDG_STATE_HOME:-}" ]; then
    base="$XDG_STATE_HOME"
  elif [ -n "${HOME:-}" ]; then
    base="$HOME"
  else
    return 1
  fi
  case "$base" in
    /*) ;;
    *) return 1 ;;
  esac
  if [ -z "${XDG_STATE_HOME:-}" ]; then base="$base/.local/state"; fi
  printf '%s\n' "$base/cc-lane/phase.json"
}

route_phase_read() {
  # route_phase_read [<file>] — 단계 기록의 정규형 한 줄
  # `{state, phase, until_epoch, burst_length_s}`. `state` 는 absent·valid·corrupt 이고
  # valid 가 아니면 나머지는 null 이다. 언제나 rc 0 이고 아무것도 만들지 않으며 표준
  # 오류에 쓰지 않는다 — 단계를 못 읽어도 판정은 쉼으로 계속된다. 인자가 없으면
  # absent 다. 심링크·일반 파일이 아닌 것과 상대 경로는 손상이다. 부재를 가르는 규칙은
  # `route_borrow_read` 와 같다.
  local f p out
  local absent='{"state":"absent","phase":null,"until_epoch":null,"burst_length_s":null}'
  local corrupt='{"state":"corrupt","phase":null,"until_epoch":null,"burst_length_s":null}'
  if [ $# -lt 1 ]; then
    printf '%s\n' "$absent"
    return 0
  fi
  f="$1"
  case "$f" in
    /*) ;;
    *) printf '%s\n' "$corrupt"; return 0 ;;
  esac
  if [ -L "$f" ]; then
    printf '%s\n' "$corrupt"
    return 0
  fi
  if [ -e "$f" ]; then
    if [ ! -f "$f" ]; then
      printf '%s\n' "$corrupt"
      return 0
    fi
  else
    p="$f"
    while :; do
      p="${p%/*}"
      [ -n "$p" ] || p=/
      if [ -e "$p" ] || [ -L "$p" ] || [ "$p" = / ]; then break; fi
    done
    if [ -d "$p" ] && [ -x "$p" ]; then
      printf '%s\n' "$absent"
    else
      printf '%s\n' "$corrupt"
    fi
    return 0
  fi
  out=$(jq -c -s --arg schema "$ROUTE_PHASE_SCHEMA" "$(route__jq_lib)"' rt_phase_norm($schema)' "$f" 2>/dev/null) \
    || out="$corrupt"
  [ -n "$out" ] || out="$corrupt"
  printf '%s\n' "$out"
}

route__phase_now() {
  # route__phase_now — 지금 이 셸의 상태 루트에서 읽은 단계 기록. 경로를 유도할 수
  # 없으면 absent 다 — 차용과 달리 단계를 모르는 것은 쉼으로 읽히는 정상 상태다.
  local f
  if f=$(route__phase_path); then
    route_phase_read "$f"
  else
    route_phase_read
  fi
}

route__phase_read_main() {
  # phase-read [<file>] — `{"path":P,"phase":<정규형>}` 한 줄과 rc 0. 인자가 없으면
  # `route__phase_path` 의 경로를 읽고, 경로를 유도할 수 없으면 `path` 는 null 이다.
  local f r
  if [ $# -gt 1 ]; then
    printf '%s\n' 'usage: route.sh phase-read [<file>]' >&2
    return 2
  fi
  if [ $# -eq 1 ]; then
    f="$1"
    r=$(route_phase_read "$f")
  elif f=$(route__phase_path); then
    r=$(route_phase_read "$f")
  else
    f=''
    r=$(route_phase_read)
  fi
  jq -n -c --arg path "$f" --argjson phase "$r" '{path: (if $path == "" then null else $path end), phase: $phase}'
}

route__frames_of_file() {
  # route__frames_of_file <log> — 로그 한 파일의 창별 마지막 판독. 최상위
  # `utilization`·`rateLimitType` 은 읽지 않는다. 관측 시각은 그 프레임 앞의 마지막
  # 타임스탬프 프레임의 것이고, 앞에 타임스탬프가 없는 프레임은 버린다. 파일
  # mtime 은 쓰지 않는다 — 살아 있는 스테이지의 로그는 프레임 뒤에도 자라서 미지여야
  # 할 창을 알려진 창으로 만든다.
  local f="${1:-}"
  if [ -z "$f" ] || [ ! -f "$f" ]; then
    printf '%s\n' '{"five_hour":null,"seven_day":null}'
    return 0
  fi
  jq -n -R -c "$(route__jq_lib)"' rt_frames_of_file' "$f" 2>/dev/null \
    || printf '%s\n' '{"five_hour":null,"seven_day":null}'
}

route__stage_ids_of() {
  # route__stage_ids_of <lineage> — 그 계보의 로그를 `stage_log_path` 에 물을 이름들.
  # 교대 계보 `shift#<n>` 의 로그는 드라이버가 `shift-<n>` 으로 부른다. 이 변환이
  # 사는 자리는 여기 하나다.
  case "${1:-}" in
    '') return 0 ;;
    'shift#'*) printf '%s\n' "shift-${1#shift#}" ;;
    *) printf '%s\n%s\n' "$1" "$1.retry" ;;
  esac
}

route_frames_read() {
  # route_frames_read <table> <run_id> — 이 런의 자기 임대 키에서 시작해 로그
  # 프레임을 그 임대의 계정에 귀속한 배열. 임대 없는 로그는 버린다 — 런의 좌석으로
  # 귀속하면 A 의 사용량이 B 에 붙고, 그것은 모르는 것보다 나쁘다. stale 임대도
  # 귀속에는 쓴다. 표는 락 없이 한 번 읽는다.
  local t="${1:-}" run="${2:-}" pfx f lin acct sid p fr out=""
  if [ -z "$run" ] || [ -z "${RUN_DIR:-}" ] || [ ! -d "$t" ]; then
    printf '[]\n'
    return 0
  fi
  pfx=$(route__enc "$run") || { printf '[]\n'; return 0; }
  for f in "$t/$pfx+"*.lease; do
    [ -f "$f" ] || continue
    lin=$(jq -r '.lineage // empty' "$f" 2>/dev/null) || continue
    acct=$(jq -r '.account // empty' "$f" 2>/dev/null) || continue
    if [ -z "$lin" ] || [ -z "$acct" ]; then continue; fi
    while IFS= read -r sid; do
      [ -n "$sid" ] || continue
      p=$(stage_log_path "$sid" 2>/dev/null) || continue
      [ -f "$p" ] || continue
      fr=$(route__frames_of_file "$p") || continue
      fr=$(printf '%s' "$fr" | jq -c --arg a "$acct" \
        '(.) as $r | ("five_hour", "seven_day") as $w | select(($r[$w] | type) == "object")
         | {account: $a, observed_at_epoch: $r[$w].observed_at_epoch, windows: {($w): {u: $r[$w].u, resets_at: $r[$w].resets_at}}}') || continue
      out=$(printf '%s\n%s' "$out" "$fr")
    done <<EOF
$(route__stage_ids_of "$lin")
EOF
  done
  printf '%s\n' "$out" | jq -s -c '.'
}

route__config_json() {
  # route__config_json <cap_bp|null> — 출하 상수를 값 그대로 옮긴 `config`.
  jq -cn \
    --argjson k5 "$ROUTE_K_FIVE_HOUR" --argjson k7 "$ROUTE_K_SEVEN_DAY" --argjson ks "$ROUTE_K_SHIFT" \
    --argjson c5 "$ROUTE_C_FIVE_HOUR" --argjson c7 "$ROUTE_C_SEVEN_DAY" \
    --argjson tl "$ROUTE_TTL_STAGE_LOG_S" --argjson tt "$ROUTE_TTL_TRACKER_S" --argjson to "$ROUTE_TTL_OAUTH_USAGE_S" \
    --argjson ff "$ROUTE_FILE_STALE_FACTOR" --argjson cap "${1:-null}" \
    --argjson ca "$ROUTE_COST_MAX_AGE_S" --argjson cn "$ROUTE_COST_MAX_N" --argjson cm "$ROUTE_COST_MIN_N" \
    --argjson f5 "$ROUTE_COST_FLOOR_FIVE_HOUR" --argjson f7 "$ROUTE_COST_FLOOR_SEVEN_DAY" \
    --argjson hf "$ROUTE_COST_HYG_MIN_FRAMES" --argjson hc "$ROUTE_COST_HYG_MIN_COVER" \
    --argjson rm "$ROUTE_REST_MIN_MASS" \
    --argjson at "$ROUTE_AFFINITY_TTL_S" --argjson ah "$ROUTE_AFFINITY_HOLD_PCT" \
    --argjson an "$ROUTE_ASK_RESUME_N" \
    '{k: {default: {five_hour: $k5, seven_day: $k7}, shift: {five_hour: $ks, seven_day: $ks}},
      c: {five_hour: {default: $c5, by_kind: {}, by_group: {}}, seven_day: {default: $c7, by_kind: {}, by_group: {}}},
      cost: {max_age_s: $ca, max_n: $cn, min_n: $cm, floor: {five_hour: $f5, seven_day: $f7},
             hygiene: {min_frames: $hf, min_cover: $hc}},
      cap_bp: $cap, ttl_s: {"stage-log": $tl, tracker: $tt, "oauth-usage": $to}, file_stale_factor: $ff, rest_min_mass: $rm,
      affinity: {ttl_s: $at, hold_pct: $ah}, ask: {resume_n: $an}}'
}

route_cost_samples_read() {
  # route_cost_samples_read <dir> — 문맥 조립이 `--rawfile` 로 읽을 표본 파일의 경로.
  # 파일이 없으면 /dev/null 이고, 일반 파일이 아니거나 읽을 수 없거나
  # `ROUTE_COST_READ_MAX_BYTES` 를 넘으면 경고하고 /dev/null 이다. 디렉터리를 만들지
  # 않는다. 표본은 인자로 넘기지 않는다 — 상한까지 찬 저장소는 `ARG_MAX` 를 넘는다.
  local f="${1:-}/samples.jsonl" sz
  if [ ! -e "$f" ]; then
    printf '%s\n' /dev/null
    return 0
  fi
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    route__warn "비용 표본을 읽을 수 없어 기본값으로 판정한다: $f"
    printf '%s\n' /dev/null
    return 0
  fi
  sz=$(wc -c < "$f" 2>/dev/null | tr -d '[:space:]')
  case "$sz" in
    ''|*[!0-9]*)
      route__warn "비용 표본의 크기를 읽을 수 없어 기본값으로 판정한다: $f"
      printf '%s\n' /dev/null
      return 0 ;;
  esac
  if [ "$sz" -gt "$ROUTE_COST_READ_MAX_BYTES" ]; then
    route__warn "비용 표본이 ${ROUTE_COST_READ_MAX_BYTES} 바이트를 넘어 기본값으로 판정한다: $f (${sz})"
    printf '%s\n' /dev/null
    return 0
  fi
  printf '%s\n' "$f"
}

route_cost_table() {
  # 표준 입력의 문맥 하나 → 그 문맥으로 계산한 비용 표. 칸마다 값·표본 수·가장
  # 오래된 `t_end` 를 낸다.
  jq -c "$(route__jq_lib)"' rt_cost_table(.)' || return 2
}

route__pin_of() {
  # route__pin_of <request-json> — 요청의 고정 계정 한 줄. 요청의 `pin_lane`(모든 공백
  # 문자를 뺀 값)이 있으면 그 값, 없고 런 디렉터리에 `fleet-lane` 기록이 있으면 그 첫
  # 줄을 같은 규칙으로 읽은 값이고, 기록이 비었으면 `-` 다. 둘 다 없으면 빈 문자열이다.
  # 문맥 수집과 셸의 PARK 가 같은 값을 읽도록 이 한 곳에서만 읽는다.
  local pin
  pin=$(printf '%s' "${1:-}" | jq -r 'if (.pin_lane | type) == "string" then .pin_lane else "" end' 2>/dev/null) || pin=""
  pin=$(printf '%s' "$pin" | tr -d '[:space:]')
  if [ -z "$pin" ] && [ -n "${RUN_DIR:-}" ] && [ -e "$RUN_DIR/fleet-lane" ]; then
    pin=$( { head -n 1 "$RUN_DIR/fleet-lane" 2>/dev/null || true; } | tr -d '[:space:]')
    pin=${pin:--}
  fi
  printf '%s' "$pin"
}

route__pin_source_of() {
  # route__pin_source_of <request-json> — 요청 고정의 출처 한 줄. 요청의 `pin_lane`(모든
  # 공백 문자를 뺀 값)이 비지 않았고 `pin_source` 가 `host`·`run-record` 가운데 하나일
  # 때만 그 값이고, 그 밖은 빈 문자열이다. `fleet-lane` 에서 얻은 고정에는 출처가 없다.
  printf '%s' "${1:-}" | jq -r '
    if ((.pin_lane | type) == "string") and ((.pin_lane | gsub("\\s"; "")) != "")
       and (.pin_source == "host" or .pin_source == "run-record")
    then .pin_source else "" end' 2>/dev/null || true
}

route_history_read() {
  # route_history_read <now> — cc-lane 사용 이력에서 계정마다 창 `rt_hist_win` 보다 앞서
  # 가장 늦게 관측된 주간 줄 하나: `{<account>: {org_hash, u, resets_at, observed_at}}`.
  # 읽는 파일은 t = now - 창 의 UTC 날짜 파일과 그 전날 파일 가운데 있는 것뿐이다. 날짜는
  # jq 로 만든다 — `date -r`·`date -d` 는 BSD 와 GNU 에서 갈린다. 디렉터리나 파일이 없거나
  # 읽기가 실패하면 `{}` 이고 rc 는 언제나 0 이다 — 이력을 못 읽은 판정은 주 평균 속도로
  # 계속된다. cc-lane 이 쓰는 파일이라 읽기만 한다.
  local now="${1:-}" dir days d out
  local files=()
  dir="${XDG_STATE_HOME:-$HOME/.local/state}/cc-lane/usage-history"
  if [ -d "$dir" ] \
     && days=$(jq -rn --argjson now "$now" "$(route__jq_lib)"'
                 ($now - rt_hist_win) as $t | ($t - 86400 | strftime("%Y-%m-%d")), ($t | strftime("%Y-%m-%d"))' 2>/dev/null); then
    for d in $days; do
      [ -f "$dir/$d.jsonl" ] && files+=("$dir/$d.jsonl")
    done
  fi
  out='{}'
  if [ "${#files[@]}" -gt 0 ]; then
    out=$(jq -n -R -c --argjson now "$now" "$(route__jq_lib)"' rt_history_of_lines($now)' "${files[@]}" 2>/dev/null) || out='{}'
    [ -n "$out" ] || out='{}'
  fi
  printf '%s\n' "$out"
}

route_gather_context() {
  # route_gather_context <request-json> <seat-config-dir> — 활성 경로의 문맥.
  # 좌석 디렉터리는 호출자가 이미 얻은 `resolve_account` 의 답이다 — 해석기를
  # 다시 부르지 않는다. 5시간 상한은 호출 시점의 `RUN_PACE_SESSION_WINDOW_PCT_MAX`
  # 에서 bp 로 옮긴다. 그 변수가 없는 셸에서는 null 이 되고 결정은 rc 2 로 닫힌다.
  # 비용 표본은 원문 그대로 `cost_samples` 에 싣고, 저장소 때문에 rc 2 로 닫지 않는다.
  local req="${1:-}" seat="${2:-}" now inv irc=0 inventory usage table leases frames run_id cap cfg bpath borrow bpj
  local costs prog out phase lane aff psrc host history
  now=$(date -u +%s) || return 2
  printf '%s' "$req" | jq -e 'type == "object"' >/dev/null 2>&1 || return 2
  # 급함. 런 디렉터리의 급함 표지가 유효하면(`run_urgent_source` 가 출처를 내면) 교대가
  # 아닌 요청에 `urgent: true` 를 더한다. 표지는 런 기동이나 사람의 도중 표시 명령이 쓴다.
  # 급하지 않으면 요청 바이트는 그대로다.
  if [ -n "${RUN_DIR:-}" ] && declare -F run_urgent_source >/dev/null 2>&1 \
     && [ -n "$(run_urgent_source "$RUN_DIR" 2>/dev/null)" ] \
     && ! printf '%s' "$req" | jq -e '.kind == "shift"' >/dev/null 2>&1; then
    req=$(printf '%s' "$req" | jq -c '. + {urgent: true}') || return 2
  fi
  inv="${RUN_DIR:-}/inventory.json"
  if [ -n "${RUN_DIR:-}" ]; then
    route_inventory_check "$inv" 2>/dev/null || irc=$?
  else
    irc=2
  fi
  case "$irc" in
    0) inventory=$(jq -c '{state: "valid", accounts: .accounts}' "$inv") || return 2 ;;
    1) inventory='{"state":"corrupt","accounts":[]}' ;;
    *) inventory='{"state":"absent","accounts":[]}' ;;
  esac
  usage=$(route_usage_read "${XDG_STATE_HOME:-$HOME/.local/state}/cc-lane/usage.json" "$now") || return 2
  # 차용 기록과 그 경로. 경로는 `lease-txn` 의 잠금 아래 재판독이 같은 파일을 보도록
  # 문맥으로 넘긴다 — 그 프로세스가 자기 환경으로 다시 계산하면 다른 파일을 볼 수 있다.
  if bpath=$(route__borrow_path); then
    borrow=$(route_borrow_read "$bpath") || return 2
    bpj=$(jq -cn --arg p "$bpath" '$p') || return 2
  else
    borrow='{"state":"corrupt"}'
    bpj=null
  fi
  # 운용 단계 기록. 판독기는 언제나 rc 0 이라 `|| return 2` 로 부르지 않는다 — 단계를
  # 못 읽은 판정은 쉼으로 계속된다.
  phase=$(route__phase_now)
  table="$(run_pace_root)/leases"
  leases=$(route__table_read "$table" "$(boot_epoch 2>/dev/null || true)") || return 2
  run_id=$(printf '%s' "$req" | jq -r '.run_id // ""') || return 2
  frames=$(route_frames_read "$table" "$run_id") || return 2
  case "${RUN_PACE_SESSION_WINDOW_PCT_MAX:-}" in
    ''|*[!0-9]*) cap=null ;;
    *) cap=$((RUN_PACE_SESSION_WINDOW_PCT_MAX * 100)) ;;
  esac
  cfg=$(route__config_json "$cap") || return 2
  costs=$(route_cost_samples_read "$(run_pace_root)/costs")
  # 대여 좌석 고정. fleet 이 대여 레인으로 띄운 런의 런 디렉터리에만 있는 기록이고, 첫
  # 줄이 고정 계정이다. 기록이 있는데 비었으면 어느 계정과도 맞지 않는 값으로 고정해
  # 고정 없는 런으로 열리지 않게 한다. 기록이 없으면 `seat` 의 바이트는 그대로다.
  #
  # 요청 단위 고정이 먼저다. 요청의 `pin_lane` 은 그 한 스테이지를 정해진 레인에만
  # 띄우라는 요청이고(시각 발행 단계가 호스트 파일의 `lane` 으로 싣는다), 있으면
  # 런 단위 `fleet-lane` 기록보다 앞서 `seat.lane` 이 된다. 그 뒤 고정 판정은 같다.
  lane=$(route__pin_of "$req")
  # 고정의 출처. 요청 단위 고정에 출처가 실렸을 때만 `seat.pin_source` 가 되고, 없으면
  # `seat` 의 바이트는 그대로다. 이관 판정은 출처가 있는 고정에만 든다.
  psrc=$(route__pin_source_of "$req")
  # 호스트 포화. fleet 센서가 state.json 에 발행한 호스트 블록을 읽기만 한다. 스키마가
  # 같고, 계산 시각이 낡음 한도 안이고, 블록의 상태가 `ok` 일 때만 값이고 그 밖은 null 이다.
  # 이 판독 때문에 rc 2 로 닫지 않는다 — 모르면 막지 않는다.
  host=null
  if [ -n "${RUN_PACE_SCHEMA:-}" ] && [ -n "${RUN_PACE_STALE_SECONDS:-}" ] && [ -f "$(run_pace_root)/state.json" ]; then
    host=$(jq -c --arg s "$RUN_PACE_SCHEMA" --argjson now "$now" --argjson stale "$RUN_PACE_STALE_SECONDS" '
      if (type == "object") and .schema == $s and ((.computed_at_epoch | type) == "number")
         and (($now - .computed_at_epoch) <= $stale)
         and ((.host | type) == "object") and .host.state == "ok"
      then .host | {saturated: (.saturated == true), ratio_permille, ncpu, sampled_at_epoch}
      else null end' "$(run_pace_root)/state.json" 2>/dev/null) || host=null
    [ -n "$host" ] || host=null
  fi
  # 런의 직전 계정 기록. 없거나 파싱되지 않거나 스키마·형이 틀리면 null 이고, 이 기록
  # 때문에 rc 2 로 닫지 않는다 — 기록이 없을 때와 같은 판정으로 계속된다.
  aff=null
  if [ -n "${RUN_DIR:-}" ] && [ -f "$RUN_DIR/route-affinity" ]; then
    aff=$(jq -c -s --arg s "$ROUTE_AFFINITY_SCHEMA" \
      'if length == 1 and (.[0] | type) == "object" and .[0].schema == $s and (.[0].run_id | type) == "string"
          and (.[0].account | type) == "string" and (.[0].at_epoch | type) == "number"
       then .[0] | {schema, run_id, account, at_epoch} else null end' "$RUN_DIR/route-affinity" 2>/dev/null) || aff=null
    [ -n "$aff" ] || aff=null
  fi
  # 사용 이력의 기준점. 판독기는 언제나 rc 0 이라 `|| return 2` 로 부르지 않는다.
  history=$(route_history_read "$now")
  prog='{now: $now, request: $req, inventory: $inv, usage: $usage, frames: $frames, leases: $leases,
      sticky: ([$leases.items[] | select(.run_id == $req.run_id and .kind == "grant" and .live == true) | .account] | unique),
      seat: ({config_dir: $seat} + (if $lane == "" then {} else {lane: $lane} end)
             + (if $lane == "" or $psrc == "" then {} else {pin_source: $psrc} end)), config: $cfg, deadline: ($req.deadline // null),
      borrow: $borrow, borrow_path: $bp, phase: $phase, cost_samples: $cost_samples, affinity: $aff, host: $host,
      history: $history}'
  set -- --argjson now "$now" --argjson req "$req" --argjson inv "$inventory" --argjson usage "$usage" \
    --argjson leases "$leases" --argjson frames "$frames" --argjson cfg "$cfg" --arg seat "$seat" \
    --argjson borrow "$borrow" --argjson bp "$bpj" --argjson phase "$phase" --arg lane "$lane" --arg psrc "$psrc" --argjson aff "$aff" \
    --argjson host "$host" --argjson history "$history"
  # 판독 사이에 파일이 사라지거나 바뀌어 읽기가 실패하면 표본 없이 한 번 더 조립한다.
  if ! out=$(jq -cn "$@" --rawfile cost_samples "$costs" "$prog" 2>/dev/null); then
    [ "$costs" = /dev/null ] && return 2
    route__warn "비용 표본을 읽지 못해 기본값으로 판정한다: $costs"
    out=$(jq -cn "$@" --rawfile cost_samples /dev/null "$prog") || return 2
  fi
  printf '%s\n' "$out"
}

# ---------------------------------------------------------------------------
# 기기 임대 표. 파일 하나가 계보 하나다: `<enc(run_id)>+<enc(lineage)>.lease`.
# 임시 이름 `.<key>.lease.tmp.<pid>` 는 점 파일이라 목록 글롭에 오르지 않고 결코
# `.lease` 로 끝나지 않는다 — cc-lane 이 이 표를 읽기 전용으로 보므로 계약의
# 일부다. 목록은 셸 글롭이지 `find` 가 아니다. `find -name` 은 점 파일도 나열한다.
# ---------------------------------------------------------------------------
route__fp() { TZ=UTC0 cc_proc_fingerprint "$1"; }

route__alive() {
  # route__alive <pid> <recorded-fp> — 네 갈래. 지금 지문이 있고 기록과 같으면 산다
  # (남의 사용자 프로세스에서 `kill -0` 이 EPERM 으로 실패해도). 있고 다르면 pid
  # 재사용이라 죽음. 지문을 못 읽었으면 `kill -0` 이 판정한다 — 모르는 것은 센다.
  local now_fp
  now_fp=$(route__fp "$1")
  if [ -n "$now_fp" ]; then
    [ "$now_fp" = "${2:-}" ]
    return
  fi
  kill -0 "$1" 2>/dev/null
}

route__nonce() { od -An -N16 -tx1 /dev/urandom | tr -d ' \n'; }

route__dir_mtime() {
  # 디렉터리의 mtime. `cc_mtime` 은 파일 전용이라 디렉터리에 빈 값을 낸다.
  [ -e "${1:-}" ] || return 0
  date -u -r "$1" +%s 2>/dev/null || true
}

route__holders_json() {
  # route__holders_json <pid>... — 보유자 배열. 자기 `$$`, 살아 있지 않은 pid,
  # 지문을 읽을 수 없는 pid 는 거부한다(rc 2). 보유자는 명시적으로만 들어온다.
  local p fp one out="" sep=""
  for p in "$@"; do
    case "$p" in
      ''|0|*[!0-9]*) return 2 ;;
    esac
    [ "$p" != "$$" ] || return 2
    fp=$(route__fp "$p")
    [ -n "$fp" ] || return 2
    one=$(jq -cn --argjson pid "$p" --arg fp "$fp" '{pid: $pid, fp: $fp}') || return 2
    out="${out}${sep}${one}"
    sep=","
  done
  [ -n "$sep" ] || return 2
  printf '[%s]\n' "$out"
}

route__lock_try_break() {
  # rc 0 이면 락이 없어졌거나 깼다. 소유자가 죽었을 때만 깬다 — 나이로 깨면 잠든
  # 기기에서 깨어난 뒤 살아 있는 락을 깬다. `rm -rf` 직전에 소유자 기록을 다시 읽어
  # 바뀌지 않았을 때만 지운다. 기록이 없는 락(획득 도중의 창)은 살아 있는 것으로
  # 보되 오래되면 깬다.
  local lk="$1" o="$1/owner" rec rec2 pid fp mt now
  if [ -f "$o" ]; then
    rec=$(cat "$o" 2>/dev/null) || return 1
    pid=$(printf '%s\n' "$rec" | sed -n '1p')
    fp=$(printf '%s\n' "$rec" | sed -n '2p')
    case "$pid" in
      ''|*[!0-9]*) ;;
      *)
        if [ -n "$fp" ]; then
          route__alive "$pid" "$fp" && return 1
        else
          kill -0 "$pid" 2>/dev/null && return 1
        fi
        rec2=$(cat "$o" 2>/dev/null) || return 1
        [ "$rec" = "$rec2" ] || return 1
        rm -rf "$lk"
        return 0 ;;
    esac
  fi
  [ -e "$lk" ] || return 0
  mt=$(route__dir_mtime "$lk")
  [ -n "$mt" ] || return 1
  now=$(date -u +%s)
  [ $((now - mt)) -gt "$ROUTE_LEASE_LOCK_ORPHAN_S" ] || return 1
  if [ -f "$o" ]; then
    rec2=$(cat "$o" 2>/dev/null) || return 1
    [ "${rec:-}" = "$rec2" ] || return 1
  fi
  rm -rf "$lk"
  return 0
}

route__lease_budget() {
  # route__lease_budget <declared-s> <test-s> — 잠금 대기 예산. 시험 이음매 값은 양의
  # 정수이고 선언값보다 작을 때만 쓴다 — 시험의 대기를 줄일 수는 있어도 출하 대기를
  # 늘릴 수는 없다. 그 밖의 값(빈 값 포함)은 무시하고 선언값을 낸다.
  local t="${2:-}"
  case "$t" in
    ''|*[!0-9]*) printf '%s' "$1"; return 0 ;;
  esac
  t=$((10#$t))
  if [ "$t" -gt 0 ] && [ "$t" -lt "$1" ]; then
    printf '%s' "$t"
  else
    printf '%s' "$1"
  fi
}

# 두 예산의 시험 이음매. `route_lease_hold` 가 띄우는 `bash route.sh lease-hold` 하위
# 프로세스는 환경을 물려받으므로, 소싱 전 `readonly` 선언이 닿지 않는 게이트 시험도
# 잠금을 오래 쥐는 경쟁자를 수 초 안에 끝낸다. 상수 줄은 언제나 출하값을 선언한다.
route__lock_wait_s() {
  route__lease_budget "$ROUTE_LEASE_LOCK_WAIT_S" "${CC_ROUTE_LEASE_LOCK_WAIT_TEST_SECONDS:-}"
}
route_lease_hold_wait_s() {
  # 감독자의 자기 보유가 넘기는 예산. 감독자의 보유 총예산은 이 값의 두 배다.
  # 파견 act 가 감독자를 보유자로 세우려 다시 시도하는 총예산으로도 쓰인다.
  route__lease_budget "$ROUTE_LEASE_HOLD_WAIT_S" "${CC_ROUTE_LEASE_HOLD_WAIT_TEST_SECONDS:-}"
}

route__lock_acquire() {
  # route__lock_acquire <table> [<budget-s>] — rc 0 쥠 / 3 대기 초과 / 4 표에 락을 만들
  # 수 없음. 예산이 없으면 `ROUTE_LEASE_LOCK_WAIT_S` 다. 예산 0 은 대기 없는 한 번
  # 시도다 — `mkdir` 을 한 번만 해 보고, 잡지 못하면 깨기도 기다리기도 없이 rc 3.
  # 소유자는 이 프로세스의 `$$` 다 — 명령 치환 안에서 잡으면 드라이버가 소유자로
  # 적혀, 치환이 죽어도 락이 살아 있는 것처럼 남는다. trap 은 쥔 경우에만 놓는다.
  # 락이 없는데 `mkdir` 이 실패하면 기다려도 풀리지 않으므로 곧바로 rc 4 다. 깨기가
  # 성공한 뒤에도 예산을 다시 본다 — 깨기와 재획득이 계속 엇갈려도 끝이 있어야 한다.
  local lk="$1/.lock" start now budget="${2:-}"
  [ -n "$budget" ] || budget=$(route__lock_wait_s)
  start=$(date -u +%s)
  while :; do
    now=$(date -u +%s)
    if [ "$budget" -gt 0 ]; then
      [ $((now - start)) -lt "$budget" ] || return 3
    fi
    if mkdir "$lk" 2>/dev/null; then
      if printf '%s\n%s\n' "$$" "$(route__fp "$$")" > "$lk/owner.tmp.$$" 2>/dev/null; then
        mv -f "$lk/owner.tmp.$$" "$lk/owner" 2>/dev/null || rm -f "$lk/owner.tmp.$$" 2>/dev/null
      fi
      ROUTE_LOCK_DIR="$lk"
      trap 'route__lock_release' EXIT
      trap 'route__lock_release; exit 130' INT
      trap 'route__lock_release; exit 143' TERM
      return 0
    fi
    if [ ! -e "$lk" ] && [ ! -w "$1" ]; then
      return 4
    fi
    [ "$budget" -gt 0 ] || return 3
    if route__lock_try_break "$lk"; then
      continue
    fi
    sleep 1
  done
}

route__lock_release() {
  local lk="${ROUTE_LOCK_DIR:-}" pid
  [ -n "$lk" ] || return 0
  ROUTE_LOCK_DIR=""
  trap - EXIT INT TERM
  pid=$(sed -n '1p' "$lk/owner" 2>/dev/null) || pid=""
  if [ "$pid" = "$$" ]; then
    rm -rf "$lk"
  fi
  return 0
}

route__table_read() {
  # route__table_read <table> <boot-epoch> — 표의 판독: `state`(absent|valid|corrupt),
  # 생존이 붙은 `items`, `corrupt`, `stale_corrupt`. 목록과 판독 사이에 사라진 파일은
  # 반납으로 읽는다. 파싱되지 않는 파일 중 mtime 이 부팅 시각보다 이른 것은
  # stale-깨짐이다 — 그 보유자는 부팅과 함께 모두 죽었으니 예약을 알 수 없는 것이
  # 아니라 살아 있지 않은 것이다. 부팅 시각이 빈 값이면 건너뛰기가 없다.
  local t="${1:-}" boot="${2:-}" f raw parsed p mt k lines i pid fp stale="" bad="" live="" tab
  local files=()
  tab=$(printf '\t')
  case "$boot" in
    *[!0-9]*) boot="" ;;
  esac
  if [ ! -e "$t" ] && [ ! -L "$t" ]; then
    printf '%s\n' '{"state":"absent","items":[],"corrupt":[],"stale_corrupt":[]}'
    return 0
  fi
  if [ ! -d "$t" ] || [ ! -r "$t" ] || [ ! -x "$t" ]; then
    jq -cn --arg p "$t" '{state: "corrupt", items: [], corrupt: [{path: $p, key: null, why: "unlistable"}], stale_corrupt: []}'
    return 0
  fi
  for f in "$t"/*.lease; do
    if [ -e "$f" ] || [ -L "$f" ]; then
      files+=("$f")
    fi
  done
  route__hook_listed "$t"
  if [ "${#files[@]}" -eq 0 ]; then
    printf '%s\n' '{"state":"absent","items":[],"corrupt":[],"stale_corrupt":[]}'
    return 0
  fi
  raw=$(jq -n -R -c 'reduce inputs as $l ({}; .[input_filename] += [$l])' "${files[@]}" 2>/dev/null) || true
  [ -n "$raw" ] || raw='{}'
  parsed=$(jq -cn --argjson raw "$raw" --arg schema "$ROUTE_LEASE_SCHEMA" \
           "$(route__jq_lib)"' rt_parse_table($raw; $ARGS.positional; $schema)' --args "${files[@]}") || return 2
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ ! -e "$p" ] && [ ! -L "$p" ]; then continue; fi
    mt=$(cc_mtime "$p")
    if [ -n "$boot" ] && [ -n "$mt" ] && [ "$mt" -lt "$boot" ]; then
      stale=$(printf '%s\n%s' "$stale" "$p")
    else
      bad=$(printf '%s\n%s' "$bad" "$p")
    fi
  done <<EOF
$(printf '%s' "$parsed" | jq -r '.unparsed[]')
EOF
  lines=$(printf '%s' "$parsed" | jq -r '.items | to_entries[] | .key as $i | .value.holders[] | "\($i)\t\(.pid)\t\(.fp)"') || return 2
  while IFS="$tab" read -r i pid fp; do
    [ -n "$i" ] || continue
    case " $live " in
      *" $i "*) continue ;;
    esac
    if route__alive "$pid" "$fp"; then
      live="$live $i"
    fi
  done <<EOF
$lines
EOF
  k=$(printf '%s' "$live" | tr ' ' '\n')
  jq -cn --argjson parsed "$parsed" --arg stale "$stale" --arg bad "$bad" --arg live "$k" \
    "$(route__jq_lib)"' rt_table_final($parsed; $stale; $bad; $live)'
}

route__lease_read() {
  # route__lease_read <file> <key> — 유효한 기록이면 그 JSON, 아니면 rc 1.
  [ -f "${1:-}" ] || return 1
  jq -c -e --arg key "$2" --arg schema "$ROUTE_LEASE_SCHEMA" \
    "$(route__jq_lib)"' if rt_lease_why($key; $schema) == null then . else error("invalid") end' "$1" 2>/dev/null
}

route__lease_is_live() {
  # route__lease_is_live <record-json> — 보유자 하나라도 살아 있으면 산다.
  local lines pid fp tab
  tab=$(printf '\t')
  lines=$(printf '%s' "$1" | jq -r '.holders[] | "\(.pid)\t\(.fp)"') || return 1
  while IFS="$tab" read -r pid fp; do
    [ -n "$pid" ] || continue
    if route__alive "$pid" "$fp"; then return 0; fi
  done <<EOF
$lines
EOF
  return 1
}

route__lease_put() {
  # route__lease_put <table> <key> <record-json> — 임시 파일에 쓰고 판독자와 같은
  # 스키마 검사를 통과한 뒤에만 `mv -f` 로 제자리에 옮긴다. 제자리 `> file` 은 락을
  # 잡지 않는 판독자에게 잘린 창을 보인다. 실패하면 임시 파일을 지우고 rc 4.
  local t="$1" key="$2" tmp="$1/.$2.lease.tmp.$$"
  if ! printf '%s\n' "$3" > "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 4
  fi
  if ! jq -e --arg key "$key" --arg schema "$ROUTE_LEASE_SCHEMA" \
       "$(route__jq_lib)"' rt_lease_why($key; $schema) == null' "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp" 2>/dev/null
    return 4
  fi
  if ! mv -f "$tmp" "$t/$key.lease" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 4
  fi
  return 0
}

route__lease_cmp_delete() {
  # route__lease_cmp_delete <file> <nonce> [kind] — nonce 가 같을 때만 지운다.
  # 없거나 다르면 성공한 무동작이다.
  local n k
  [ -f "${1:-}" ] || return 0
  n=$(jq -r '.nonce // empty' "$1" 2>/dev/null) || return 0
  [ -n "$n" ] && [ "$n" = "${2:-}" ] || return 0
  if [ -n "${3:-}" ]; then
    k=$(jq -r '.kind // empty' "$1" 2>/dev/null) || return 0
    [ "$k" = "$3" ] || return 0
  fi
  rm -f "$1"
  return 0
}

route__decide_with() {
  # route__decide_with <ctx-json> <leases-json> — 표를 끼운 문맥으로 순수 결정.
  printf '%s' "$1" | jq -c --argjson leases "$2" --arg schema "$ROUTE_LEASE_SCHEMA" \
    "$(route__jq_lib)"' .leases = $leases | rt_decide($schema)'
}

route__revalidate() {
  # route__revalidate <ctx-json> <leases-json> <record-json> — 쓴 뒤 다시 읽은 표에서
  # 자기 항목을 포함한 합이 부등식과 미지 그룹 상한을 지키는지. rc 0 지킴 / 1 어김 /
  # 2 판정 불가. 락 소유자 하나가 죽어 두 깨기 주체가 겨루면 락 두 개가 동시에
  # 쥐어질 수 있고, 그때 과다 입장을 닫는 것이 이 판정이다.
  local r
  r=$(printf '%s' "$1" | jq -c --argjson leases "$2" --argjson rec "$3" --arg schema "$ROUTE_LEASE_SCHEMA" \
      "$(route__jq_lib)"' .leases = $leases | rt_revalidate($schema; $rec)') || return 2
  [ "$r" = "true" ] && return 0
  return 1
}

route__txn_fallback() {
  # route__txn_fallback <ctx-json> <reason> <record-json|null> — 거래가 결정을 끝까지
  # 가져가지 못했을 때의 봉투. 교대는 좌석으로 떨어진다 — 교대는 기다리지 않는다.
  printf '%s' "$1" | jq -c --arg reason "$2" --argjson rec "${3:-null}" \
    "$(route__jq_lib)"' rt_txn_fallback($reason; $rec)'
}

route__emit() { printf '%s' "$1" | jq -c 'del(.txn)'; }

route__observe() {
  # route__observe <table> <ctx-json> <leases-json|null> <op> <envelope-json> — 관측 로그에
  # 한 줄. 위치는 표의 형제 `observe/route.jsonl` 이라 경로를 환경에서 따로 해석하지
  # 않는다. GRANT·WAIT 만 남기고 PARK·휴면은 남기지 않는다. 락은 표 락과 따로 잡는다 —
  # 부르는 자리는 모두 표 락을 놓은 뒤다. 어디서 실패하든 경고 한 줄만 내고 줄을
  # 버리며 rc 0 이다. 표준 출력에는 쓰지 않는다.
  local table="$1" ctx="$2" leases="$3" op="$4" env="$5" od f line size now tmp rc=0
  case "$(printf '%s' "$env" | jq -r '(.verdict == "GRANT" or .verdict == "WAIT") and (.dormant != true)' 2>/dev/null)" in
    true) ;;
    *) return 0 ;;
  esac
  od="$(dirname "$table")/observe"
  f="$od/route.jsonl"
  line=$(printf '%s' "$ctx" | jq -c --argjson leases "$leases" --argjson env "$env" --arg op "$op" \
         --arg schema "$ROUTE_LEASE_SCHEMA" --arg oschema "$ROUTE_OBSERVE_SCHEMA" \
         "$(route__jq_lib)"' (if $leases == null then . else .leases = $leases end)
           | rt_observe_line($schema; $oschema; $env; $op)' 2>/dev/null) || line=""
  if [ -z "$line" ]; then
    route__warn "관측 줄을 만들지 못해 버린다 ($f)"
    return 0
  fi
  if [ ! -d "$od" ]; then
    mkdir -p "$od" 2>/dev/null || [ -d "$od" ] || {
      route__warn "관측 로그 디렉터리를 만들지 못해 줄을 버린다 ($od)"
      return 0
    }
  fi
  route__lock_acquire "$od" || {
    rc=$?
    route__warn "관측 로그 락을 잡지 못해 줄을 버린다 ($od, rc=$rc)"
    return 0
  }
  if ! printf '%s\n' "$line" >> "$f" 2>/dev/null; then
    route__lock_release
    route__warn "관측 로그에 덧붙이지 못해 줄을 버린다 ($f)"
    return 0
  fi
  size=$(wc -c < "$f" 2>/dev/null | tr -d '[:space:]')
  case "$size" in
    ''|*[!0-9]*) size=0 ;;
  esac
  if [ "$size" -gt "$ROUTE_OBSERVE_MAX_BYTES" ]; then
    now=$(printf '%s' "$ctx" | jq -r '.now')
    tmp="$od/.route.jsonl.tmp.$$"
    if jq -n -R -r --arg oschema "$ROUTE_OBSERVE_SCHEMA" --argjson cut "$((now - ROUTE_OBSERVE_KEEP_S))" \
         --argjson max "$ROUTE_OBSERVE_MAX_BYTES" "$(route__jq_lib)"' rt_observe_prune($oschema; $cut; $max)' \
         "$f" > "$tmp" 2>/dev/null \
       && mv -f "$tmp" "$f" 2>/dev/null; then
      :
    else
      rm -f "$tmp" 2>/dev/null
      route__warn "관측 로그를 정리하지 못했다 ($f)"
    fi
  fi
  route__lock_release
  return 0
}

route__txn_say() {
  # route__txn_say <table> <ctx-json> <leases-json|null> <op> <명령…> — 명령이 낸 봉투
  # 한 줄을 그대로 내고 그 rc 를 돌려준다. 명령이 성공했을 때만 내기 직전에 관측
  # 줄을 쓴다. 봉투·표준 출력·rc 는 관측 로그가 없을 때와 같다.
  local t="$1" c="$2" l="$3" o="$4" out rc=0
  shift 4
  out=$("$@") || rc=$?
  [ -n "$out" ] || return "$rc"
  [ "$rc" != "0" ] || route__observe "$t" "$c" "$l" "$o" "$out"
  printf '%s\n' "$out"
  return "$rc"
}

route__txn_undo() {
  # route__txn_undo <table> <key> <prior-json|''> <record-json> — 차용 때문에 방금 쓴
  # 임대를 되돌린다. 잠금 아래 판독에서 그 키에 살아 있던 자기 기록이 있으면 그것을
  # 되쓴다 — 쓴 기록이 이전 nonce 를 지닐 수 있어 nonce 로 지우면 아직 도는 이전
  # 보유자의 울타리까지 지운다. 없으면 쓴 기록의 nonce 로 지운다. 되쓰기가 실패하면
  # rc 4 이고 쓴 파일은 그대로 둔다 — 지우면 살아 있는 이전 보유자의 울타리가 사라진다.
  if [ -n "$3" ]; then
    route__lease_put "$1" "$2" "$3" || return 4
    return 0
  fi
  route__lease_cmp_delete "$1/$2.lease" "$(printf '%s' "$4" | jq -r '.nonce')"
}

route__txn_main() {
  # lease-txn --table <dir> --now <n> --boot-epoch <n|''> --holder <pid>...
  # 표준 입력의 문맥 → 표준 출력의 봉투. 락 아래에서 표를 다시 읽고 결정한다.
  # 모든 임대 쓰기(보유 포함) 뒤에는 문맥의 `borrow_path` 에서 차용 기록을 디스크로
  # 다시 읽는다 — cc-lane 은 intent 를 쓴 뒤 이 표를 읽으므로, 둘 중 하나는 반드시
  # 상대를 본다. 쓴 임대가 기증자 계정이거나 기증자 디렉터리이면 되돌리고 경합으로
  # 물러서고, 새로 놓는 쓰기가 손상 기록을 보면 되돌리고 PARK 한다. 되돌리기는 잠금
  # 아래 판독에서 살아 있던 자기 기록의 복원이 먼저이고, 없을 때만 nonce 로 지운다.
  # 예산을 더하는 쓰기(새 부여, 재부여, 살아 있지 않은 자기 임대 위의 재입장,
  # 호출자가 아직 받지 못한 기존 임대의 멱등 반환)는 그 뒤 표를 다시 읽어 재검증하고,
  # 어기면 자기 항목을 nonce 로 지운 뒤 WAIT 를 낸다. 타이브레이크는 두지 않는다 —
  # 어긴 집합을 본 재검증자가 자기를 철회하는 규칙만이 이중 보유에서도 안전하다.
  # 표 디렉터리가 없으면 락 없이 빈 표로 결정하고, 쓰기가 필요할 때만 만든 뒤 락
  # 아래에서 다시 결정한다. GRANT·WAIT 봉투를 내는 출구는 모두 내기 직전에 그 결정이
  # 쓴 표로 관측 줄 하나를 남기고, 그 실패는 경고뿐이라 봉투와 rc 를 바꾸지 않는다.
  local table="" now="" boot="" ctx holders nonce out op rec key rc leases dl absent bpath prior bnew bv ctx2 urc
  local hs=()
  absent='{"state":"absent","items":[],"corrupt":[],"stale_corrupt":[]}'
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || return 2
    case "$1" in
      --table) table="$2" ;;
      --now) now="$2" ;;
      --boot-epoch) boot="$2" ;;
      --holder) hs+=("$2") ;;
      *) return 2 ;;
    esac
    shift 2
  done
  [ -n "$table" ] || return 2
  case "$now" in
    ''|*[!0-9]*) return 2 ;;
  esac
  case "$boot" in
    *[!0-9]*) return 2 ;;
  esac
  ctx=$(cat) || return 2
  holders=$(route__holders_json ${hs[@]+"${hs[@]}"}) || return 2
  nonce=$(route__nonce)
  [ -n "$nonce" ] || return 4
  # `borrow_path` 는 키가 있어야 하고 `null` 이거나 절대 경로 문자열이다. 이 검사는
  # 표 부재 갈래보다 앞이라 두 갈래 모두에 걸린다.
  ctx=$(printf '%s' "$ctx" | jq -c --argjson now "$now" --argjson h "$holders" --arg n "$nonce" \
        'if type == "object" and has("borrow_path")
            and ((.borrow_path == null) or (((.borrow_path | type) == "string") and (.borrow_path | startswith("/"))))
         then (.now = $now | .request.holders = $h | .fresh_nonce = $n) else error("ctx") end') || return 2
  bpath=$(printf '%s' "$ctx" | jq -j '.borrow_path // empty') || return 2

  if [ ! -e "$table" ] && [ ! -L "$table" ]; then
    out=$(route__decide_with "$ctx" "$absent") || return 2
    op=$(printf '%s' "$out" | jq -r '.txn.op')
    if [ "$op" = "none" ]; then
      route__txn_say "$table" "$ctx" "$absent" none route__emit "$out"
      return 0
    fi
    mkdir -p "$table" 2>/dev/null || return 4
  fi

  rc=0
  route__lock_acquire "$table" || rc=$?
  if [ "$rc" != "0" ]; then
    [ "$rc" = "3" ] || return "$rc"
    route__txn_say "$table" "$ctx" null none route__txn_fallback "$ctx" "lease-lock-busy" null
    return 0
  fi
  route__hook_locked "$table"
  leases=$(route__table_read "$table" "$boot") || { route__lock_release; return 2; }
  dl="$leases"
  out=$(route__decide_with "$ctx" "$leases") || { route__lock_release; return 2; }
  route__hook_decided "$table"
  op=$(printf '%s' "$out" | jq -r '.txn.op') || { route__lock_release; return 2; }
  case "$op" in
    none) ;;
    hold|write)
      rec=$(printf '%s' "$out" | jq -c '.txn.record') || { route__lock_release; return 2; }
      key=$(printf '%s' "$out" | jq -r '.lease_key') || { route__lock_release; return 2; }
      # 복원 원본: 잠금 아래 판독에서 이 키의 파일이고 살아 있던 자기 기록. nonce 로
      # 고르지 않는다 — 새로 놓는 재부여가 살아 있는 자기 임대를 덮는 경우를 놓친다.
      prior=$(printf '%s' "$ctx" | jq -c --argjson leases "$leases" --arg path "$table/$key.lease" \
              '.request as $r
               | [($leases.items // [])[] | select((.run_id == $r.run_id) and (.lineage == $r.lineage))
                  | select((.live == true) and (.path == $path))] | .[0]
               | if . == null then empty else del(.live, .path) end') || { route__lock_release; return 2; }
      if ! route__lease_put "$table" "$key" "$rec"; then
        route__lock_release
        return 4
      fi
      route__hook_written "$table"
      # 차용 재판독. 판정은 위에서부터: 새로 놓는 쓰기의 손상 > 기증자 적중 > 새로 놓는
      # 대여 쓰기의 차용 기록 `none` 아님 > 진행. 이어 가는 쓰기(보유, 멱등 재부여)는
      # 손상과 차용 중에도 진행한다. 대여 등록은 문맥의 인벤토리 행으로 판정한다 —
      # 이 jq 는 `rt_prep` 을 돌리지 않는다. 급한 기증 그룹 부여 기록(`urgent_donor: true`)은
      # 다시 읽은 차용이 `borrowed` 이고 `share: true` 일 때만 기증자 적중으로 보지 않는다 —
      # 새로 놓는 쓰기와 이어 가는 쓰기가 같다. 공유가 사라졌으면 적중이다.
      bv=""
      if [ -n "$bpath" ]; then
        bnew=$(route_borrow_read "$bpath") || bv=fail
      else
        bnew='{"state":"corrupt"}'
      fi
      if [ -z "$bv" ]; then
        ctx2=$(printf '%s' "$ctx" | jq -c --argjson b "$bnew" '.borrow = $b') || bv=fail
      fi
      if [ -z "$bv" ]; then
        bv=$(printf '%s' "$ctx2" | jq -r --argjson rec "$rec" "$(route__jq_lib)"'
              .borrow as $b
              | if $b.state == "corrupt" then (if $rec.nonce == .fresh_nonce then "corrupt" else "go" end)
                elif ($b | rt_borrowing) and (($rec.account == $b.donor.id) or ($rec.config_dir == $b.donor.config_dir))
                     and ((($rec.urgent_donor? == true) and ($b.state == "borrowed") and ($b.share == true)) | not) then "hit"
                elif ($rec.nonce == .fresh_nonce) and ($b.state != "none") and (.inventory.state == "valid")
                     and any((.inventory.accounts // [])[]; (type == "object") and (.id == $rec.account) and rt_enrolled) then "lend"
                else "go" end') || bv=fail
      fi
      if [ "$bv" != "go" ]; then
        urc=0
        route__txn_undo "$table" "$key" "$prior" "$rec" || urc=$?
        route__lock_release
        [ "$urc" = "0" ] || return 4
        case "$bv" in
          corrupt) route__txn_say "$table" "$ctx2" "$dl" none route__txn_fallback "$ctx2" "borrow-record-corrupt" "$rec" ;;
          hit|lend) route__txn_say "$table" "$ctx2" "$dl" none route__txn_fallback "$ctx2" "lease-contention" "$rec" ;;
          *) return 2 ;;
        esac
        return
      fi
      if [ "$op" = "write" ]; then
        rc=0
        leases=$(route__table_read "$table" "$boot") || rc=2
        route__hook_revalidate "$table"
        if [ "$rc" = "0" ]; then
          route__revalidate "$ctx" "$leases" "$rec" || rc=$?
        fi
        if [ "$rc" != "0" ]; then
          route__lease_cmp_delete "$table/$key.lease" "$(printf '%s' "$rec" | jq -r '.nonce')"
          route__lock_release
          [ "$rc" = "1" ] || return 2
          route__txn_say "$table" "$ctx2" "$dl" none route__txn_fallback "$ctx2" "lease-contention" "$rec"
          return 0
        fi
      fi ;;
    *)
      route__lock_release
      return 2 ;;
  esac
  route__lock_release
  route__txn_say "$table" "$ctx" "$dl" "$op" route__emit "$out"
}

route__hold_main() {
  # lease-hold <table> <run_id> <lineage> <nonce> <pid> [<wait-s>] — 락 아래 nonce 비교
  # 뒤 보유자를 더한다. rc 0 더함 / 1 없음·nonce 불일치·깨짐 / 5 stale / 2 인자·보유자
  # 거부 / 3 락 대기 초과 / 4 쓰기 실패. stale 임대는 되살리지 않는다 — 합에서 빠진
  # 예약이 입장 없이 돌아오면 안 된다. 호출자는 다시 입장한다.
  #
  # <wait-s> 는 잠금 대기 예산(양의 정수, 아니면 rc 2)이다. 없으면 입장과 같은
  # `ROUTE_LEASE_LOCK_WAIT_S` 다. 긴 예산(`route_lease_hold_wait_s`)을 넘기는 호출처는
  # 감독자의 자기 보유 하나다.
  local t="${1:-}" key f rec h rc=0 wait_s=""
  [ $# -eq 5 ] || [ $# -eq 6 ] || return 2
  [ -n "$4" ] || return 2
  if [ $# -eq 6 ]; then
    case "$6" in
      ''|*[!0-9]*) return 2 ;;
    esac
    wait_s=$((10#$6))
    [ "$wait_s" -gt 0 ] || return 2
  fi
  key=$(route__key "$2" "$3") || return 2
  h=$(route__holders_json "$5") || return 2
  [ -d "$t" ] || return 1
  route__lock_acquire "$t" ${wait_s:+"$wait_s"} || return $?
  f="$t/$key.lease"
  rec=$(route__lease_read "$f" "$key") || { route__lock_release; return 1; }
  if [ "$(printf '%s' "$rec" | jq -r '.nonce')" != "$4" ]; then
    route__lock_release
    return 1
  fi
  if ! route__lease_is_live "$rec"; then
    route__lock_release
    return 5
  fi
  rec=$(printf '%s' "$rec" | jq -c --argjson h "$h" '.holders = ((.holders + $h) | unique_by(.pid))') || rc=2
  if [ "$rc" = "0" ] && ! route__lease_put "$t" "$key" "$rec"; then rc=4; fi
  route__lock_release
  [ "$rc" = "0" ] || return "$rc"
  printf '%s\n' "$rec"
}

route__release_main() {
  # lease-release <table> <run_id> <lineage> <nonce> — 락 아래 nonce 비교 삭제.
  local key
  [ $# -eq 4 ] || return 2
  key=$(route__key "$2" "$3") || return 2
  [ -d "$1" ] || return 0
  route__lock_acquire "$1" || return $?
  route__lease_cmp_delete "$1/$key.lease" "$4"
  route__lock_release
  return 0
}

route__release_run_main() {
  # lease-release-run <table> <run_id> — 런 스코프 park·중단에서 그 런의 임대 전부.
  # `enc(run_id)` 에는 날 `+` 가 없으므로 `<enc>+` 접두는 그 런의 키만 맞는다.
  local pfx f
  [ $# -eq 2 ] || return 2
  case "$2" in
    ''|.*) return 2 ;;
  esac
  pfx=$(route__enc "$2") || return 2
  [ -d "$1" ] || return 0
  route__lock_acquire "$1" || return $?
  for f in "$1/$pfx+"*.lease; do
    if [ -e "$f" ] || [ -L "$f" ]; then rm -f "$f"; fi
  done
  route__lock_release
  return 0
}

route__has_holder_main() {
  # lease-has-holder <table> <run_id> <lineage> <nonce> <pid> — 잠금을 잡지 않는 보유
  # 확인. 그 계보의 임대 파일 하나만 읽어, nonce 가 같고 보유자 목록에 그 pid 가
  # 있으며 그 pid 의 지금 지문이 기록된 지문과 같으면 rc 0. 파일 없음·판독 실패·
  # nonce 다름·pid 없음·지문 다름(지금 지문을 못 읽은 경우 포함)은 rc 1, 인자 수·빈
  # 값·키 유도 실패는 rc 2.
  #
  # 거짓 양성이 없는 이유: 임대 쓰기는 임시 파일 뒤 `mv -f` 라 잘린 파일이 보이지
  # 않고, 보유자 목록은 hold 가 더하기만 한다. 임대가 바뀌는 다른 길은 파일째 지우기
  # (해제, 런 해제, nonce 비교 삭제)와 새 nonce 로 덮는 재입장뿐이어서, 어느 쪽이든
  # 파일 없음이나 nonce 다름으로 rc 1 이다.
  local t="${1:-}" key rec fp
  [ $# -eq 5 ] || return 2
  [ -n "$t" ] && [ -n "$4" ] || return 2
  case "$5" in
    ''|0|*[!0-9]*) return 2 ;;
  esac
  key=$(route__key "$2" "$3") || return 2
  rec=$(route__lease_read "$t/$key.lease" "$key") || return 1
  [ "$(printf '%s' "$rec" | jq -r '.nonce')" = "$4" ] || return 1
  fp=$(printf '%s' "$rec" | jq -r --argjson p "$5" '[.holders[] | select(.pid == $p) | .fp] | .[0] // empty') || return 1
  [ -n "$fp" ] || return 1
  [ "$(route__fp "$5")" = "$fp" ] || return 1
  return 0
}

route__sweep_done_main() {
  # lease-sweep-done <table> <key> <nonce> [<key> <nonce> …] — 끝난 런 훑기의 잠금
  # 아래 삭제. 후보 판정은 호출자 셸의 `route_lease_sweep_done` 이 하고, 이 동사는
  # 받은 짝마다 nonce 가 그대로일 때만 지운다(`route__lease_cmp_delete`) — 판정과
  # 삭제 사이에 재입장이 같은 키를 새 nonce 로 덮었으면 남는다. 잠금은 기다리지 않는
  # 한 번 시도이고, 못 잡으면 아무것도 지우지 않고 rc 3 이다. 짝이 없거나 홀수, 키가
  # 임대 파일 이름 하나 꼴(`/` 없음, `.` 으로 시작하지 않음)이 아니거나 nonce 가 빈
  # 값이면 rc 2. 표 디렉터리가 없으면 rc 0.
  local t="${1:-}" i k n
  [ $# -ge 3 ] || return 2
  [ -n "$t" ] || return 2
  shift
  [ $(($# % 2)) -eq 0 ] || return 2
  local -a a=("$@")
  i=0
  while [ "$i" -lt "${#a[@]}" ]; do
    k=${a[$i]}; n=${a[$((i + 1))]}
    case "$k" in
      ''|.*|*/*) return 2 ;;
    esac
    [ -n "$n" ] || return 2
    i=$((i + 2))
  done
  [ -d "$t" ] || return 0
  route__lock_acquire "$t" 0 || return $?
  i=0
  while [ "$i" -lt "${#a[@]}" ]; do
    route__lease_cmp_delete "$t/${a[$i]}.lease" "${a[$((i + 1))]}"
    i=$((i + 2))
  done
  route__lock_release
  return 0
}

route__wait_put_main() {
  # lease-wait-put --table <dir> --now <n> --run-id <r> --lineage <l> --account <id>
  #                --config-dir <dir> --holder <pid>... [--kind <stage kind>]
  # 락 아래에서 `kind: wait` 항목을 쓴다. `seq` 는 표 안 최댓값 + 1 이고, 같은 키의
  # 대기 항목이 이미 있으면 그 자리를 지킨다. 예약은 싣지 않는다. 스테이지 종류는
  # `stage_kind` 로 싣는다(`--kind` 가 없거나 비면 null) — 양보 판정이 앞선 대기자의
  # 몫을 그 종류로 센다. 같은 키에 다시 넣으면 종류는 이번 값으로 쓴다. 같은 키에
  # 부여가 있으면 거부한다(rc 1). `--urgent 1` 이면 항목에 `urgent: true` 를 싣고, 없거나
  # 다른 값이면 싣지 않는다 — 급한 대기 항목은 대기 순위에서 급하지 않은 항목의 앞이다.
  #
  # `--group <g> --inventory <file>` 은 `--account`·`--config-dir` 대신 그룹의 대표
  # 계정을 고른다 — 그 인벤토리에서 새 부여를 받을 수 있는(`enabled`) 계정 중 그
  # 그룹에 드는 가장 작은 id. WAIT 봉투는 조직 그룹이면 계정을 싣지 않으므로, 항목이
  # 그룹으로 세어지려면 그 그룹에 속한 계정 하나가 있어야 한다. 고를 계정이 없으면
  # rc 3 이고 아무것도 쓰지 않는다.
  local t="" now="" run="" lin="" acct="" dir="" grp="" invf="" kind="" urg="" key holders nonce leases rec rc=0 usage pick
  local hs=()
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || return 2
    case "$1" in
      --table) t="$2" ;;
      --now) now="$2" ;;
      --run-id) run="$2" ;;
      --lineage) lin="$2" ;;
      --account) acct="$2" ;;
      --config-dir) dir="$2" ;;
      --group) grp="$2" ;;
      --inventory) invf="$2" ;;
      --holder) hs+=("$2") ;;
      --kind) kind="$2" ;;
      --urgent) urg="$2" ;;
      *) return 2 ;;
    esac
    shift 2
  done
  case "$now" in
    ''|*[!0-9]*) return 2 ;;
  esac
  if [ -n "$grp" ]; then
    [ -z "$acct" ] && [ -z "$dir" ] && [ -n "$invf" ] || return 2
    route_inventory_check "$invf" >/dev/null 2>&1 || return 3
    usage=$(route_usage_read "${XDG_STATE_HOME:-$HOME/.local/state}/cc-lane/usage.json" "$now") || return 2
    pick=$(jq -r --argjson usage "$usage" --arg g "$grp" "$(route__jq_lib)"'
             rt_orgs({usage: $usage}) as $o
             | [(.accounts // [])[] | select(.unattended == "enabled") | select(rt_group_of($o; .id) == $g)]
             | sort_by(.id) | .[0] // empty | "\(.id)\t\(.config_dir)"' "$invf" 2>/dev/null) || return 2
    [ -n "$pick" ] || return 3
    acct=${pick%%"$(printf '\t')"*}
    dir=${pick#*"$(printf '\t')"}
  fi
  if [ -z "$t" ] || [ -z "$acct" ] || [ -z "$dir" ]; then return 2; fi
  key=$(route__key "$run" "$lin") || return 2
  holders=$(route__holders_json ${hs[@]+"${hs[@]}"}) || return 2
  nonce=$(route__nonce)
  [ -n "$nonce" ] || return 4
  mkdir -p "$t" 2>/dev/null || return 4
  route__lock_acquire "$t" || return $?
  leases=$(route__table_read "$t" "") || rc=2
  if [ "$rc" = "0" ]; then
    rec=$(jq -cn --argjson leases "$leases" --arg run "$run" --arg lin "$lin" --arg acct "$acct" --arg dir "$dir" \
          --arg nonce "$nonce" --argjson now "$now" --argjson holders "$holders" --arg schema "$ROUTE_LEASE_SCHEMA" \
          --arg kind "$kind" --arg urg "$urg" \
          "$(route__jq_lib)"' rt_wait_record($leases; $run; $lin; $acct; $dir; $nonce; $now; $holders; $schema; $kind; $urg == "1")' 2>/dev/null) || rc=1
  fi
  if [ "$rc" = "0" ] && ! route__lease_put "$t" "$key" "$rec"; then rc=4; fi
  route__lock_release
  [ "$rc" = "0" ] || return "$rc"
  printf '%s\n' "$rec"
}

route__wait_drop_main() {
  # lease-wait-drop <table> <run_id> <lineage> <nonce> — 대기 항목만 nonce 비교 삭제.
  local key
  [ $# -eq 4 ] || return 2
  key=$(route__key "$2" "$3") || return 2
  [ -d "$1" ] || return 0
  route__lock_acquire "$1" || return $?
  route__lease_cmp_delete "$1/$key.lease" "$4" wait
  route__lock_release
  return 0
}

route__halt_hold_dir() {
  # route__halt_hold_dir <lease-table-dir> — 보호 기록 디렉터리. 임대 표 디렉터리의
  # 형제 `holds` 다. 경로를 따로 짓지 않으므로 상태 루트를 덮어쓴 런에서도 두 디렉터리가
  # 같은 루트에 있다.
  printf '%s/holds' "$(dirname "$1")"
}

route__halt_hold_put_main() {
  # halt-hold-put --table <lease-table-dir> --run-id <r> --key <k> --lineage <l>
  #               --account <id> --config-dir <abs> --session-id <s> --run-dir <abs>
  #               --halted-at <epoch>
  #
  # 답을 기다리며 멈춘 스테이지가 어느 계정에 묶였는지를 임대 표 밖에 남긴다. 이 머리
  # 주석이 보호 기록 본문 규칙의 코드 쪽 권위이고, cc-lane 의 판독기
  # `Sources/CCLaneKit/Inventory/HaltHoldTable.swift` 의 머리 주석이 이 주석을 가리킨다.
  #
  # - 위치: 임대 표 디렉터리의 형제 `holds/`. 없으면 임대 표 디렉터리처럼 만든다.
  # - 이름: `<rt_enc(run_id)>+<rt_enc(key)>.hold`. `key` 는 멈춘 단계의 키(세그먼트 id
  #   또는 런 범위 단계 id)이고, 한 런의 한 키에 기록은 하나뿐이라 다시 멈추면 덮어쓴다.
  # - 본문: JSON 객체 하나, `jq -c` 의 출력 꼴. 필드 순서는 `schema`(글자 그대로
  #   `cc-cmds-hold v1`), `run_id`, `key`, `lineage`, `account`, `config_dir`(절대 경로),
  #   `session_id`, `run_dir`(절대 경로), `halted_at_epoch`(정수) 이다.
  # - 쓰기: 같은 디렉터리의 `.` 으로 시작하고 `.hold` 로 끝나지 않는 임시 파일에 쓴 뒤
  #   `mv` 로 바꾼다. 판독기는 `.` 으로 시작하거나 `.hold` 로 끝나지 않는 이름을 읽지 않는다.
  # - 생존: `run_dir` 가 디렉터리로 있고 `run_dir/done` 이 없거나 비어 있을 때만 산다.
  #   쓸 때마다 그렇지 않은 다른 기록을 지운다. 이미 없는 파일은 오류가 아니므로 두
  #   감독자가 동시에 치워도 결과가 같다.
  #
  # 값은 모두 인자로 받고 시각도 환경도 스스로 읽지 않는다. 그래서 아래 입력은 늘 아래
  # 본문을 낸다(두 레포의 시험이 이 예시를 바이트까지 같게 쓴다).
  #   --run-id 20261022-5ac0f2a9 --key D1 --lineage B:D1#1 --account u6
  #   --config-dir /Users/example/.claude-u6 --session-id 00000000-0000-4000-8000-000000000000
  #   --run-dir /Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9 --halted-at 1792682789
  #   {"schema":"cc-cmds-hold v1","run_id":"20261022-5ac0f2a9","key":"D1","lineage":"B:D1#1","account":"u6","config_dir":"/Users/example/.claude-u6","session_id":"00000000-0000-4000-8000-000000000000","run_dir":"/Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9","halted_at_epoch":1792682789}
  #
  # rc 0 씀 / 2 인자 거부 / 4 디렉터리·쓰기 실패.
  local t="" run="" k="" lin="" acct="" dir="" sid="" rd="" at="" d name body tmp f frd
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || return 2
    case "$1" in
      --table) t="$2" ;;
      --run-id) run="$2" ;;
      --key) k="$2" ;;
      --lineage) lin="$2" ;;
      --account) acct="$2" ;;
      --config-dir) dir="$2" ;;
      --session-id) sid="$2" ;;
      --run-dir) rd="$2" ;;
      --halted-at) at="$2" ;;
      *) return 2 ;;
    esac
    shift 2
  done
  if [ -z "$t" ] || [ -z "$lin" ] || [ -z "$acct" ] || [ -z "$sid" ]; then return 2; fi
  case "$dir" in /*) ;; *) return 2 ;; esac
  case "$rd" in /*) ;; *) return 2 ;; esac
  case "$at" in
    ''|*[!0-9]*) return 2 ;;
  esac
  name=$(route__key "$run" "$k") || return 2
  [ -n "$name" ] || return 2
  body=$(jq -cn --arg schema "$ROUTE_HALT_HOLD_SCHEMA" --arg run "$run" --arg k "$k" --arg lin "$lin" \
         --arg acct "$acct" --arg dir "$dir" --arg sid "$sid" --arg rd "$rd" --argjson at "$at" \
         '{schema: $schema, run_id: $run, key: $k, lineage: $lin, account: $acct, config_dir: $dir,
           session_id: $sid, run_dir: $rd, halted_at_epoch: $at}' 2>/dev/null) || return 2
  d=$(route__halt_hold_dir "$t")
  if [ ! -d "$d" ]; then
    mkdir -p "$d" 2>/dev/null || [ -d "$d" ] || return 4
  fi
  tmp="$d/.$name.tmp.$$"
  if ! printf '%s\n' "$body" > "$tmp" 2>/dev/null || ! mv -f "$tmp" "$d/$name.hold" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 4
  fi
  for f in "$d"/*.hold; do
    [ -f "$f" ] || continue
    [ "$f" != "$d/$name.hold" ] || continue
    frd=$(jq -r '.run_dir // empty | strings' "$f" 2>/dev/null) || continue
    case "$frd" in /*) ;; *) continue ;; esac
    if [ ! -d "$frd" ] || [ -s "$frd/done" ]; then rm -f "$f" 2>/dev/null || :; fi
  done
  return 0
}

route__halt_hold_drop_main() {
  # halt-hold-drop --table <lease-table-dir> --run-id <r> --key <k> — 그 키의 보호
  # 기록을 지운다. 없으면 성공한 무동작이다.
  local t="" run="" k="" name d
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || return 2
    case "$1" in
      --table) t="$2" ;;
      --run-id) run="$2" ;;
      --key) k="$2" ;;
      *) return 2 ;;
    esac
    shift 2
  done
  [ -n "$t" ] || return 2
  name=$(route__key "$run" "$k") || return 2
  [ -n "$name" ] || return 2
  d=$(route__halt_hold_dir "$t")
  rm -f "$d/$name.hold" 2>/dev/null || :
  return 0
}

route__visual_pin_dir() {
  # route__visual_pin_dir <lease-table-dir> — 시각 고정 기록 디렉터리. 임대 표 디렉터리의
  # 형제 `visual-pins` 다. 보호 기록 디렉터리처럼 경로를 따로 짓지 않는다.
  printf '%s/visual-pins' "$(dirname "$1")"
}

route__visual_pin_put_main() {
  # visual-pin-put --table <lease-table-dir> --run-id <r> --account <id> --run-dir <abs>
  #                --pinned-at <epoch>
  #
  # 런의 시각 발행이 어느 계정에 고정됐는지를 임대 표 밖에 남긴다. cc-lane 의 차용 기증자
  # 선택은 이 기록이 겨냥한 계정의 그룹을 순위 맨 뒤로 민다. 이 머리 주석이 시각 고정 기록
  # 본문 규칙의 코드 쪽 권위이고, cc-lane 의 판독기
  # `Sources/CCLaneKit/Inventory/VisualPinTable.swift` 의 머리 주석이 이 주석을 가리킨다.
  #
  # - 위치: 임대 표 디렉터리의 형제 `visual-pins/`. 없으면 만든다.
  # - 이름: `<rt_enc(run_id)>.pin`. 런마다 하나이고 다시 쓰면 덮어쓴다. `run_id` 가
  #   비었거나 `.` 으로 시작하면 rc 2 다 — 점 파일 이름이 되어 판독기가 읽지 않는다.
  # - 본문: JSON 객체 하나, `jq -c` 의 출력 꼴에 줄바꿈 하나. 필드 순서는 `schema`(글자
  #   그대로 `cc-cmds-visual-pin v1`), `run_id`, `account`(레인 id, 곧 인벤토리 계정 id),
  #   `run_dir`(절대 경로), `pinned_at_epoch`(정수, 이 기록을 쓴 시각) 이다. 판독기는
  #   `pinned_at_epoch` 를 형식 검사에만 쓰고 판정에는 쓰지 않는다.
  # - 쓰기: 같은 디렉터리의 `.` 으로 시작하고 `.pin` 으로 끝나지 않는 임시 파일에 쓴 뒤
  #   `mv` 로 바꾼다. 쓸 때마다 살지 않는 다른 기록을 지운다. 이미 없는 파일은 오류가 아니다.
  # - 생존: `run_dir` 가 디렉터리로 있고 `run_dir/done` 이 없거나 비어 있을 때만 산다.
  #   보호 기록과 같은 규칙이다.
  #
  # 값은 모두 인자로 받고 시각도 환경도 스스로 읽지 않는다. 그래서 아래 입력은 늘 아래
  # 본문을 낸다(두 레포의 시험이 이 예시를 바이트까지 같게 쓴다).
  #   --run-id 20261022-5ac0f2a9 --account u7
  #   --run-dir /Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9 --pinned-at 1792682789
  #   {"schema":"cc-cmds-visual-pin v1","run_id":"20261022-5ac0f2a9","account":"u7","run_dir":"/Users/example/.local/state/cc-cmds/run/20261022-5ac0f2a9","pinned_at_epoch":1792682789}
  #
  # rc 0 씀 / 2 인자 거부 / 4 디렉터리·쓰기 실패.
  local t="" run="" acct="" rd="" at="" d name body tmp f frd
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || return 2
    case "$1" in
      --table) t="$2" ;;
      --run-id) run="$2" ;;
      --account) acct="$2" ;;
      --run-dir) rd="$2" ;;
      --pinned-at) at="$2" ;;
      *) return 2 ;;
    esac
    shift 2
  done
  if [ -z "$t" ] || [ -z "$acct" ]; then return 2; fi
  case "$run" in
    ''|.*) return 2 ;;
  esac
  case "$rd" in /*) ;; *) return 2 ;; esac
  case "$at" in
    ''|*[!0-9]*) return 2 ;;
  esac
  name=$(jq -rn --arg r "$run" "$(route__jq_lib)"' $r | rt_enc') || return 2
  [ -n "$name" ] || return 2
  body=$(jq -cn --arg schema "$ROUTE_VISUAL_PIN_SCHEMA" --arg run "$run" --arg acct "$acct" \
         --arg rd "$rd" --argjson at "$at" \
         '{schema: $schema, run_id: $run, account: $acct, run_dir: $rd, pinned_at_epoch: $at}' \
         2>/dev/null) || return 2
  d=$(route__visual_pin_dir "$t")
  if [ ! -d "$d" ]; then
    mkdir -p "$d" 2>/dev/null || [ -d "$d" ] || return 4
  fi
  tmp="$d/.$name.tmp.$$"
  if ! printf '%s\n' "$body" > "$tmp" 2>/dev/null || ! mv -f "$tmp" "$d/$name.pin" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null
    return 4
  fi
  for f in "$d"/*.pin; do
    [ -f "$f" ] || continue
    [ "$f" != "$d/$name.pin" ] || continue
    frd=$(jq -r '.run_dir // empty | strings' "$f" 2>/dev/null) || continue
    case "$frd" in /*) ;; *) continue ;; esac
    if [ ! -d "$frd" ] || [ -s "$frd/done" ]; then rm -f "$f" 2>/dev/null || :; fi
  done
  return 0
}

route__cost_put_main() {
  # cost-sample-put <costs-dir> --run-id <r> --lineage <l> --kind <k> --account <id> --log <file>
  # 스테이지 로그 한 파일을 요약해 저장소에 한 줄을 쓴다. 단독 프로세스라 저장소
  # 위치를 첫 인자로 받는다. 닫힌 여섯 부류 밖의 부류와 구간을 정할 수 없는 로그는
  # 쓰지 않고 rc 0 이다. 디렉터리가 없으면 그것만 만든다. 락을 못 잡으면 표본을 버리고
  # 그 rc 다. 로그는 락 밖에서 읽는다 — 수백 MB 로그를 읽는 동안 다른 작성기를 막지
  # 않는다.
  local d="${1:-}" run="" lin="" kind="" acct="" log="" line now rc=0 src tmp
  [ $# -ge 1 ] || return 2
  shift
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || return 2
    case "$1" in
      --run-id) run="$2" ;;
      --lineage) lin="$2" ;;
      --kind) kind="$2" ;;
      --account) acct="$2" ;;
      --log) log="$2" ;;
      *) return 2 ;;
    esac
    shift 2
  done
  if [ -z "$d" ] || [ -z "$run" ] || [ -z "$lin" ] || [ -z "$log" ]; then return 2; fi
  jq -en --arg k "$kind" "$(route__jq_lib)"' any(rt_cost_kinds[]; . == $k)' >/dev/null 2>&1 || return 0
  jq -en --arg a "$acct" "$(route__jq_lib)"' $a | rt_cost_acct_ok' >/dev/null 2>&1 || return 2
  [ -f "$log" ] || return 2
  now=$(date -u +%s)
  line=$(jq -n -R -c --arg run "$run" --arg lin "$lin" --arg log "$(basename "$log")" --arg kind "$kind" --arg acct "$acct" \
         --arg schema "$ROUTE_COST_SCHEMA" "$(route__jq_lib)"' rt_cost_of_log | rt_cost_line($run; $lin; $log; $kind; $acct; $schema)' \
         "$log" 2>/dev/null) || return 2
  [ -n "$line" ] || return 2
  [ "$line" != "null" ] || return 0
  if [ ! -d "$d" ]; then
    mkdir "$d" 2>/dev/null || [ -d "$d" ] || return 4
  fi
  route__lock_acquire "$d" || {
    rc=$?
    route__warn "비용 표본 락을 잡지 못해 표본을 버린다 ($d, rc=$rc)"
    return "$rc"
  }
  src="$d/samples.jsonl"
  [ -f "$src" ] || src=/dev/null
  tmp="$d/.samples.jsonl.tmp.$$"
  if jq -n -R -c --argjson new "$line" --argjson now "$now" --argjson ks "$ROUTE_COST_KEEP_S" \
       --argjson kn "$ROUTE_COST_KEEP_LINES" --arg schema "$ROUTE_COST_SCHEMA" \
       "$(route__jq_lib)"' rt_cost_store($new; $now; $ks; $kn; $schema)' "$src" > "$tmp" 2>/dev/null \
     && mv -f "$tmp" "$d/samples.jsonl" 2>/dev/null; then
    rc=0
  else
    rm -f "$tmp" 2>/dev/null
    rc=4
  fi
  route__lock_release
  return "$rc"
}

route_lease_of() {
  # route_lease_of <table> <run_id> <lineage> — 그 계보의 임대 JSON, 없으면 빈 값.
  # 깨진 기록은 빈 값과 rc 1 이다. 읽기만 하므로 락도 자기 프로세스도 필요 없다.
  local key
  [ $# -eq 3 ] || return 2
  key=$(route__key "$2" "$3") || return 2
  [ -e "$1/$key.lease" ] || return 0
  route__lease_read "$1/$key.lease" "$key" || return 1
}

# 임대를 바꾸는 API 는 모두 자기 프로세스로 돈다. 명령 치환 안에서 bash 3.2 의
# `$$` 는 부모의 pid 이고, 프로세스 안에서 락을 잡으면 드라이버가 소유자로 적힌다.
route_lease_hold() { bash "$(route__dir)/route.sh" lease-hold "$@"; }
route_lease_release() {
  # 반납 전에 그 계보의 임대를 읽어 두고, 반납이 rc 0 이면 직전 계정 기록의 시각을
  # 새로 적을지 본다. 반납의 rc 는 그대로 돌려준다.
  local own="" rc=0
  if [ $# -eq 4 ]; then own=$(route_lease_of "$1" "$2" "$3" 2>/dev/null) || own=""; fi
  bash "$(route__dir)/route.sh" lease-release "$@" || rc=$?
  if [ "$rc" = "0" ] && [ -n "$own" ]; then route__affinity_touch "$own" "$4"; fi
  return "$rc"
}
route_lease_release_run() { bash "$(route__dir)/route.sh" lease-release-run "$@"; }
route_lease_release_run_dead() {
  # route_lease_release_run_dead <table> <run_id> — 방금 `done` 을 쓴 런의 자기 정리.
  # 그 런의 기록(`<enc(run_id)>+*.lease`) 가운데 보유자가 모두 죽은 것만 지운다.
  # 런은 자기 스테이지와 감독자를 멈추지 않고 끝날 수 있으므로(마감·경계), 산 보유자가
  # 있는 기록은 남아 그 보유자의 예약을 계속 센다. 그 기록은 보유자가 죽은 뒤 끝난 런
  # 훑기가 지운다. `done` 은 호출자가 이미 썼으므로 런 디렉터리를 다시 찾지 않는다.
  #
  # 판정은 잠금 없이 하고, 삭제는 `lease-sweep-done` 이 잠금 아래 nonce 비교로 한다 —
  # 잠금은 기다리지 않는 한 번 시도다. 후보가 없으면 rc 0, 있으면 그 동사의 rc 를
  # 돌려준다(rc 3 은 잠금 경합). 인자 수·빈 값·`.` 으로 시작하는 run_id 는 rc 2.
  local t="${1:-}" pfx f key rec nonce
  local -a pairs=()
  [ $# -eq 2 ] && [ -n "$t" ] || return 2
  case "$2" in
    ''|.*) return 2 ;;
  esac
  pfx=$(route__enc "$2") || return 2
  [ -d "$t" ] || return 0
  for f in "$t/$pfx+"*.lease; do
    [ -f "$f" ] || continue
    key=${f##*/}
    key=${key%.lease}
    rec=$(route__lease_read "$f" "$key") || continue
    [ "$(printf '%s' "$rec" | jq -r '.run_id // empty' 2>/dev/null)" = "$2" ] || continue
    nonce=$(printf '%s' "$rec" | jq -r '.nonce // empty' 2>/dev/null) || continue
    [ -n "$nonce" ] || continue
    if route__lease_is_live "$rec"; then continue; fi
    pairs+=("$key" "$nonce")
  done
  [ "${#pairs[@]}" -gt 0 ] || return 0
  bash "$(route__dir)/route.sh" lease-sweep-done "$t" "${pairs[@]}"
}
route_lease_has_holder() { bash "$(route__dir)/route.sh" lease-has-holder "$@"; }
route_lease_sweep_done() {
  # route_lease_sweep_done <table> — 끝난 런의 묵은 임대 훑기. 호출자 셸에서 돈다:
  # 런 디렉터리는 run.sh 의 `rundir_of_run_id` 한 곳이 정하므로, 그 함수가 없는 셸
  # (route.sh 만 소싱했거나 단독 프로세스)에서는 rc 2 로 아무것도 하지 않는다.
  #
  # 잠금 없이 `<table>/*.lease` 만 읽는다(임시 파일은 점 파일이라 글롭에 오르지 않고
  # `.lock` 은 `.lease` 로 끝나지 않는다). 후보는 기록의 `run_id` 로 찾은 런 디렉터리가
  # 있고, 그 `done` 이 비어 있지 않으며, 보유자가 모두 죽은 기록이다 — 종류(grant·wait)는
  # 가리지 않는다. 생존 판정(`ps` 포크)은 앞의 두 거름을 통과한 기록에만 부른다.
  # `rundir_of_run_id` 가 거부한 run_id, 디렉터리가 없는 기록, `done` 이 없거나 빈 런의
  # 기록은 나이와 상관없이 후보가 아니다.
  #
  # 후보가 없으면 동사를 부르지 않고 rc 0. 있으면 키·nonce 짝을 `lease-sweep-done` 에
  # 넘기고 그 rc 를 돌려준다. rc 3(잠금 경합)은 경고 한 줄을 남긴다.
  local t="${1:-}" f key rec run_id nonce rd rc=0
  local -a pairs=()
  [ $# -eq 1 ] && [ -n "$t" ] || return 2
  declare -F rundir_of_run_id >/dev/null 2>&1 || return 2
  [ -d "$t" ] || return 0
  for f in "$t"/*.lease; do
    [ -f "$f" ] || continue
    key=${f##*/}
    key=${key%.lease}
    rec=$(route__lease_read "$f" "$key") || continue
    run_id=$(printf '%s' "$rec" | jq -r '.run_id // empty' 2>/dev/null) || continue
    nonce=$(printf '%s' "$rec" | jq -r '.nonce // empty' 2>/dev/null) || continue
    [ -n "$run_id" ] && [ -n "$nonce" ] || continue
    rd=$(rundir_of_run_id "$run_id" 2>/dev/null) || continue
    [ -n "$rd" ] && [ -d "$rd" ] && [ -s "$rd/done" ] || continue
    if route__lease_is_live "$rec"; then continue; fi
    pairs+=("$key" "$nonce")
  done
  [ "${#pairs[@]}" -gt 0 ] || return 0
  bash "$(route__dir)/route.sh" lease-sweep-done "$t" "${pairs[@]}" || rc=$?
  [ "$rc" != "3" ] || route__warn "끝난 런 임대 훑기 — 임대 표 잠금이 바빠 이번 훑기를 건너뜁니다 ($((${#pairs[@]} / 2))건)"
  return "$rc"
}
route_lease_wait_put() { bash "$(route__dir)/route.sh" lease-wait-put "$@"; }
route_lease_wait_drop() { bash "$(route__dir)/route.sh" lease-wait-drop "$@"; }
route_halt_hold_put() { bash "$(route__dir)/route.sh" halt-hold-put "$@"; }
route_halt_hold_drop() { bash "$(route__dir)/route.sh" halt-hold-drop "$@"; }
route_visual_pin_put() { bash "$(route__dir)/route.sh" visual-pin-put "$@"; }
route_cost_sample_put() { bash "$(route__dir)/route.sh" cost-sample-put "$@"; }

# ---------------------------------------------------------------------------
# 진입.
# ---------------------------------------------------------------------------
route__dormant() {
  # route__dormant <answer> [<borrow-json>] — 휴면 봉투 한 줄. 만든 봉투에서 값을
  # 되읽어 해석기의 답과 같은지 본다. jq 는 잘못된 UTF-8 을 대치 문자로 바꿔 쓰므로
  # 1단 값 하나가 봉투에 바이트 그대로 실리지 않을 수 있고, 그때 다른 경로를 조용히
  # 돌려주는 대신 아무것도 내지 않고 닫힌다. 그 밖에는 표준 오류에 한 바이트도 쓰지
  # 않는다. 둘째 인자는 호출자가 읽은 차용 기록이고, 좌석이 그 기록의 차용 좌석이거나
  # 기록이 손상이면 맨 끝에 `borrow` 를 단다. 없거나 파싱되지 않으면 인자 하나일 때와
  # 바이트가 같다.
  local ans="$1" mark='{}' env back
  if [ -n "${2:-}" ]; then
    mark=$(printf '%s' "$2" | jq -c -s --arg d "$ans" "$(route__jq_lib)"' if length == 1 then rt_borrow_mark($d; .[0]) else {} end' 2>/dev/null) \
      || mark='{}'
    [ -n "$mark" ] || mark='{}'
  fi
  env=$(jq -cn --arg d "$ans" --argjson m "$mark" '{verdict: "GRANT", basis: "single-seat", account: null, config_dir: $d, dormant: true} + $m') || return 1
  back=$(printf '%s\n' "$env" | jq -j '.config_dir') || back=""
  if [ "$back" != "$ans" ]; then
    route__warn "설정 디렉터리를 바이트 그대로 실을 수 없다"
    return 1
  fi
  printf '%s\n' "$env"
}

route__lent_unrouted() {
  # route__lent_unrouted [<request-json>] — 요청에 `pin_lane` 이 있거나 런 디렉터리에
  # `fleet-lane` 기록이 있으면 PARK lent-seat-unrouted 봉투 한 줄을 내고 rc 0, 둘 다
  # 없으면 아무것도 내지 않고 rc 1. 레인에 고정된 요청은 대여 검사 없이 좌석을 쓰지
  # 않는다. 이 자리는 인벤토리를 읽지 못한 때라 인벤토리 무효의 안내를 싣고, 봉투의
  # `account` 는 고정 계정(비어 있던 `fleet-lane` 이면 null)이다.
  local pin
  pin=$(route__pin_of "${1:-}")
  [ -n "$pin" ] || return 1
  jq -cn --arg pin "$pin" "$(route__jq_lib)"' rt_park_unrouted($pin; "invalid")'
}

route__resolve_as() {
  # route__resolve_as <guard> <request-json> — 진입의 전부. `resolve_account` 를 가장
  # 먼저, 호출마다 정확히 한 번 부른다. 실패하면 표준 출력을 비우고 그 rc 다.
  #
  #   가드 0                 → 휴면 봉투. 인벤토리·사용량·프레임·임대 표를 읽지 않고,
  #                            차용 기록만 한 번 읽어 봉투에 기증자를 적는다.
  #   가드 1, 인벤토리 부재   → 휴면 봉투(오늘과 같은 답).
  #   가드 1, 인벤토리 깨짐   → PARK inventory-corrupt. 좌석으로 떨어지면 뒷문이다.
  #   가드 1, 유효·enabled 0 → PARK no-enabled-account.
  #   가드 1, 유효            → 문맥을 모아 `lease-txn` 프로세스에 넘긴다.
  #
  # 휴면 봉투를 낼 자리에서 요청에 `pin_lane` 이 있거나 런 디렉터리에 `fleet-lane`
  # 기록이 있으면 PARK lent-seat-unrouted 다 — 레인에 고정된 요청이나 대여 좌석에
  # 고정된 런은 대여 검사 없이 좌석을 쓰지 않는다.
  local guard="${1:-0}" req="${2:-}" ans rc=0 irc=0 inv ctx now table boot pids p out pin
  local hs=()
  ans=$(resolve_account) || rc=$?
  if [ "$rc" != "0" ]; then return "$rc"; fi
  if [ "$guard" != "1" ]; then
    route__lent_unrouted "$req" && return 0
    route__dormant "$ans" "$(route__borrow_now)" || return 1
    return 0
  fi
  inv="${RUN_DIR:-}/inventory.json"
  if [ -z "${RUN_DIR:-}" ] || [ ! -e "$inv" ]; then
    route__lent_unrouted "$req" && return 0
    route__dormant "$ans" "$(route__borrow_now)" || return 1
    return 0
  fi
  route_inventory_check "$inv" || irc=$?
  # 고정 요청이 여기서 받는 PARK 도 고정 계정을 싣는다. 고정이 없으면 봉투는 그대로다.
  pin=$(route__pin_of "$req")
  case "$irc" in
    0) ;;
    1)
      if [ -n "$pin" ]; then
        jq -cn --arg pin "$pin" "$(route__jq_lib)"' rt_park("inventory-corrupt"; "cc-lane account check") + {account: rt_pin_acct($pin), why: null}'
      else
        printf '%s\n' '{"verdict":"PARK","reason":"inventory-corrupt","recovery":"cc-lane account check"}'
      fi
      return 0 ;;
    *)
      route__lent_unrouted "$req" && return 0
      route__dormant "$ans" "$(route__borrow_now)" || return 1
      return 0 ;;
  esac
  # 무인 사용이 켜진 계정이 없으면 PARK 다. 발행 전용 행에 고정된 요청만 이 가드를
  # 건너뛴다 — 그 행은 무인 꺼짐이어야 하고, 고정 행의 종류 판정이 입장을 정한다.
  if ! jq -e 'any(.accounts[]; .unattended == "enabled")' "$inv" >/dev/null 2>&1 \
     && ! { [ -n "$pin" ] && jq -e --arg pin "$pin" "$(route__jq_lib)"' any(.accounts[]; .id == $pin and rt_publish_row)' "$inv" >/dev/null 2>&1; }; then
    if [ -n "$pin" ]; then
      jq -cn --arg pin "$pin" "$(route__jq_lib)"' rt_park("no-enabled-account"; "무인 사용이 켜진 계정이 없다 — cc-lane 에서 계정 하나의 unattended 를 enabled 로 바꾼다") + {account: rt_pin_acct($pin), why: null}'
    else
      printf '%s\n' '{"verdict":"PARK","reason":"no-enabled-account","recovery":"무인 사용이 켜진 계정이 없다 — cc-lane 에서 계정 하나의 unattended 를 enabled 로 바꾼다"}'
    fi
    return 0
  fi
  ctx=$(route_gather_context "$req" "$ans") || return 2
  now=$(printf '%s' "$ctx" | jq -r '.now') || return 2
  table="$(run_pace_root)/leases"
  boot=$(boot_epoch 2>/dev/null) || boot=""
  pids=$(printf '%s' "$req" | jq -r '(.holders // [])[] | tostring') || return 2
  while IFS= read -r p; do
    if [ -n "$p" ]; then hs+=(--holder "$p"); fi
  done <<EOF
$pids
EOF
  # 거래의 봉투를 받아 두고, 내기 전에 런 디렉터리의 직전 계정 기록과 부여 기록을
  # 쓴다. 봉투는 바이트 그대로, rc 는 거래의 rc 그대로다.
  rc=0
  out=$(printf '%s' "$ctx" | bash "$(route__dir)/route.sh" lease-txn --table "$table" --now "$now" --boot-epoch "$boot" \
    ${hs[@]+"${hs[@]}"}) || rc=$?
  [ -n "$out" ] || return "$rc"
  route__affinity_grant "$req" "$out" "$now"
  printf '%s\n' "$out"
  return "$rc"
}

route__affinity_put() {
  # route__affinity_put <record-json> — 런 디렉터리의 직전 계정 기록을 같은 디렉터리의
  # 임시 파일과 `mv` 로 덮어쓴다. 실패하면 경고 한 줄과 rc 1.
  local tmp
  tmp=$(mktemp "$RUN_DIR/.route-affinity.XXXXXX" 2>/dev/null) || {
    route__warn "직전 계정 기록을 쓰지 못했다 ($RUN_DIR/route-affinity)"
    return 1
  }
  if printf '%s\n' "$1" > "$tmp" 2>/dev/null && mv -f "$tmp" "$RUN_DIR/route-affinity" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null
  route__warn "직전 계정 기록을 쓰지 못했다 ($RUN_DIR/route-affinity)"
  return 1
}

route__affinity_grant() {
  # route__affinity_grant <request-json> <envelope-json> <now> — 봉투가 계정이 있는 비휴면
  # GRANT 면 직전 계정 기록을 그 계정으로 덮어쓰고 `route-picks.jsonl` 에 고른 근거 한
  # 줄을 덧붙인다. 런 디렉터리가 없으면 아무것도 쓰지 않는다. 실패는 경고뿐이고 봉투와
  # rc 에 닿지 않는다. 부여 기록은 되읽지 않는다.
  local req="$1" env="$2" now="$3" rec line
  [ -n "${RUN_DIR:-}" ] || return 0
  case "$(printf '%s' "$env" | jq -r '.verdict == "GRANT" and .dormant != true and ((.account | type) == "string")' 2>/dev/null)" in
    true) ;;
    *) return 0 ;;
  esac
  rec=$(jq -cn --arg s "$ROUTE_AFFINITY_SCHEMA" --argjson req "$req" --argjson env "$env" --argjson now "$now" \
        '{schema: $s, run_id: $req.run_id, account: $env.account, at_epoch: $now}' 2>/dev/null) || rec=""
  if [ -n "$rec" ]; then
    route__affinity_put "$rec" || true
  else
    route__warn "직전 계정 기록을 만들지 못했다 ($RUN_DIR/route-affinity)"
  fi
  line=$(jq -cn --arg s "$ROUTE_PICK_SCHEMA" --argjson req "$req" --argjson env "$env" --argjson now "$now" \
         '{schema: $s, at_epoch: $now, run_id: $req.run_id, lineage: $req.lineage, event: $req.event,
           basis: $env.basis, account: $env.account, group: $env.group,
           picked_by: $env.order.picked_by, load5_bp: $env.order.load5_bp,
           affinity_account: $env.order.affinity_account, affinity_hold_bp: $env.order.affinity_hold_bp,
           ask_need_bp: $env.order.ask_need_bp, ask_r7_bp: $env.order.ask_r7_bp,
           ask_fits: $env.order.ask_fits, ask_avoided: $env.order.ask_avoided,
           pressure_bp_h: $env.order.pressure_bp_h, five_hour_state: $env.order.five_hour_state,
           five_hour_basis: $env.order.five_hour_basis, five_hour_mismatch: $env.order.five_hour_mismatch,
           reset_loss_bp: $env.order.reset_loss_bp, reset_loss_cands: $env.order.reset_loss_cands,
           reset_loss_rate: $env.order.reset_loss_rate}' 2>/dev/null) || line=""
  if [ -z "$line" ] || ! printf '%s\n' "$line" >> "$RUN_DIR/route-picks.jsonl" 2>/dev/null; then
    route__warn "부여 기록을 덧붙이지 못했다 ($RUN_DIR/route-picks.jsonl)"
  fi
  return 0
}

route__affinity_touch() {
  # route__affinity_touch <lease-json> <nonce> — 반납한 임대의 nonce 가 넘긴 nonce 와 같고
  # 계정이 직전 계정 기록의 계정과 같으면 기록의 `at_epoch` 만 지금으로 새로 적는다.
  # 기록의 수명을 단계가 끝난 시각부터 재기 위해서다. 다른 계정의 반납은 기록을 바꾸지 않는다.
  local f cur acct now new
  [ -n "${RUN_DIR:-}" ] || return 0
  f="$RUN_DIR/route-affinity"
  [ -f "$f" ] || return 0
  [ -n "${2:-}" ] && [ "$(printf '%s' "$1" | jq -r '.nonce // empty' 2>/dev/null)" = "$2" ] || return 0
  acct=$(printf '%s' "$1" | jq -r '.account // empty' 2>/dev/null) || return 0
  [ -n "$acct" ] || return 0
  cur=$(jq -c -s --arg s "$ROUTE_AFFINITY_SCHEMA" --arg a "$acct" \
        'if length == 1 and (.[0] | type) == "object" and .[0].schema == $s and .[0].account == $a then .[0] else empty end' \
        "$f" 2>/dev/null) || return 0
  [ -n "$cur" ] || return 0
  now=$(date -u +%s) || return 0
  new=$(printf '%s' "$cur" | jq -c --argjson now "$now" '.at_epoch = $now' 2>/dev/null) || return 0
  route__affinity_put "$new" || true
  return 0
}

route_resolve() {
  # route_resolve <request-json> — 스테이지를 띄울 설정 디렉터리의 봉투.
  #
  # 활성 경로의 GRANT·WAIT·PARK 는 모두 rc 0 이다. 비영은 해석기 실패(그 rc, 빈
  # 출력), 입력 계약 위반(rc 2), 내부 오류뿐이다. 그러므로 호출자는 `.verdict` 를
  # 먼저 읽어야 한다 — `jq -j .config_dir` 한 줄만 배선하면 WAIT·PARK 에서 `null`
  # 네 글자를 설정 디렉터리로 받는다.
  #
  # 런마다의 라우팅 판정은 `run.sh` 의 `run_routed` 에 산다. 그 함수가 정의돼 있고
  # 참일 때만 활성이다 — route.sh 만 소싱한 셸은 결코 라우팅을 켤 수 없고, 정규
  # 인벤토리는 있으나 라우팅 기록이 없는 런(기록 이전에 열린 런, 기록 생성이 실패한
  # 런)도 휴면 답을 받는다.
  if declare -F run_routed >/dev/null 2>&1 && run_routed; then
    route__resolve_as 1 "$@"
  else
    route__resolve_as 0 "$@"
  fi
}

route__usage() {
  printf '%s\n' 'usage: route.sh <lineage|classify|admit|decide|inventory-check|usage-read|frames|lease-txn|lease-hold|lease-has-holder|lease-release|lease-release-run|lease-sweep-done|lease-of|lease-wait-put|lease-wait-drop|halt-hold-put|halt-hold-drop|visual-pin-put|borrow-read|phase-read|cost-sample-put|cost-table> [args]' >&2
}

route__main() {
  # 단독 진입의 분배기. 단독 프로세스는 `run.sh` 의 설정을 하나도 갖지 않으므로
  # 표 위치·상한·부팅 시각·현재 시각은 모두 인자나 문맥으로 받는다. 휴면 스위치를
  # 읽는 서브커맨드는 없다.
  local cmd="${1:-}"
  [ $# -gt 0 ] && shift
  case "$cmd" in
    lineage) route_lineage_of "$@" ;;
    classify) route_classify ;;
    admit) route_admit ;;
    decide) route_decide ;;
    inventory-check) route_inventory_check "$@" ;;
    usage-read) route_usage_read "$@" ;;
    frames) route__frames_of_file "$@" ;;
    lease-txn) route__txn_main "$@" ;;
    lease-hold) route__hold_main "$@" ;;
    lease-has-holder) route__has_holder_main "$@" ;;
    lease-release) route__release_main "$@" ;;
    lease-release-run) route__release_run_main "$@" ;;
    lease-sweep-done) route__sweep_done_main "$@" ;;
    lease-of) route_lease_of "$@" ;;
    lease-wait-put) route__wait_put_main "$@" ;;
    lease-wait-drop) route__wait_drop_main "$@" ;;
    halt-hold-put) route__halt_hold_put_main "$@" ;;
    halt-hold-drop) route__halt_hold_drop_main "$@" ;;
    visual-pin-put) route__visual_pin_put_main "$@" ;;
    borrow-read) route__borrow_read_main "$@" ;;
    phase-read) route__phase_read_main "$@" ;;
    cost-sample-put) route__cost_put_main "$@" ;;
    cost-table) route_cost_table ;;
    *)
      route__usage
      return 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  . "$(dirname "$0")/liveness.sh"  # lint-harness-global-collisions: child-shell
  route__main "$@"
  exit $?
fi
