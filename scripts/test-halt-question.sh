#!/usr/bin/env bash
# 좌석 질문 렌더 도우미(halt-question.sh) — 긴 중단 기록이 질문 칸에 들고, 원문은 본문에 그대로 남는가.
#
# 이 스위트가 있는 이유. 좌석은 중단 기록의 질문을 질문 다이얼로그에 넣는데, 질문 칸은 한 줄에
# 정해진 분량만 보인다. 도우미는 질문 칸에 상한 안의 문장을, 본문에 원문 전체를 문단으로 나눠
# 낸다. 단언은 합성 기록마다 「질문이 상한 안의 한 줄인가」, 「어느 갈래(원문·요지·대체)를
# 탔는가」, 「선택지가 기록과 바이트 동일한가」, 「본문의 원문 부분이 공백만 다른가」를 본다.
# 도우미가 접는 규칙이 게이트의 질문 판독과 같은지는 게이트 정의를 들여오는
# test-waiting-decisions.sh 가 본다. 이 스위트는 게이트 계열을 부르지 않는다.
#
# 픽스처는 모두 이 스크립트 안에서 만드는 합성 기록이다(일반 문구와 example.invalid 주소만).
#
# Usage: bash scripts/test-halt-question.sh
#        bash scripts/test-halt-question.sh --record <기록 경로>   — 주어진 기록을 렌더해 출력하고
#                                                               분량·갈래·선택지 단언만 돌린다

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
HQ="$repo_root/plugins/cc-cmds/orchestrator/halt-question.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-halt-question-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
# 도우미는 기록의 절대 경로를 디렉터리에서 다시 구한다 — TMPDIR 끝의 / 가 겹친 꼴을 맞춰 둔다.
WORK=$(cd "$WORK" && pwd)
# 계정 줄 도우미(visual-config.sh owner)가 호스트의 cc-lane 목록과 설정을 읽지 않게 한다 —
# 레인은 기록에서만 온다.
export XDG_CONFIG_HOME="$WORK/xdg" XDG_STATE_HOME="$WORK/xdg-state"
unset CC_PIPELINE_RUN_DIR CC_PIPELINE_RUN_ID

passed=0; failed=0
ok()    { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()   { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
truthy() { if [ "$2" = "1" ]; then ok "$1"; else bad "$1" "${3:-}"; fi; }

MAX=200
MORE='…(본문에 이어짐)'
# 런의 halt/ 밖에 있는 캔버스 기록(시각-판정·디자인-시스템-판정·발행-실패)의 계정 줄.
HEAD_OUT='캔버스 계정: 확인 불가 — 정지 기록이 런의 halt 디렉터리 밖에 있습니다'

cpn() { printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | wc -c | tr -d ' '; }
nows() { printf '%s' "$1" | tr -d ' \t\r\n'; }
has() { case "$2" in *"$1"*) printf 1 ;; *) printf 0 ;; esac; }

OUT=''; rc=0
render() { OUT=$(bash "$HQ" render --record "$1" 2>"$WORK/err"); rc=$?; }
jqv() { printf '%s' "$OUT" | jq -r "$1"; }

qpart() {
  # 본문의 질문 원문 부분 — `**질문 원문**` 줄 다음부터 다음 부분의 머리 앞까지, 빈 줄 뺀 문단들.
  printf '%s\n' "$(jqv .body)" | awk '
    $0 == "**질문 원문**" { on = 1; next }
    on && (index($0, "**선택지 리스크**") == 1 || $0 == "**질문 뒤 인용 줄**" || index($0, "기록: ") == 1) { exit }
    on && $0 != "" { print }'
}

record_option_lines() {
  # 기록의 선택지 블록 줄 — `**선택지**:` 줄부터 다음 `**` 줄 또는 닫는 울타리 앞까지.
  LC_ALL=C awk '
    $0 == "<!-- /cc-pipeline-halt v1 -->" { exit }
    inb && /^\*\*/ { inb = 0 }
    /^\*\*선택지\*\*:[ \t]*$/ { inb = 1; next }
    inb && /^- `[^`]+`/ { print }' "$1"
}

json_option_lines() {
  # 출력의 선택지를 기록의 줄 꼴로 되돌린 것.
  jqv '.options[] | if .description == "" then "- `" + .label + "`" else "- `" + .label + "` — " + .description end'
}

assert_shape() {
  # assert_shape <제목> <기록> — 분량, 갈래, 선택지 바이트 동일 (실측 기록 재연에도 쓴다).
  local t="$1" f="$2" q qq name
  qq=$(jqv .question)
  # 캔버스 기록의 질문은 `<계정 줄> · ` 머리로 시작한다 — 갈래 단언은 머리 뒤를 본다.
  q=$qq
  case "$q" in '캔버스 계정: '*' · '*) q=${q#*' · '} ;; esac
  name=$(basename "$f"); name=${name%.md}
  check "$t: exit 0" "$rc" "0"
  truthy "$t: question 이 ${MAX} 코드포인트 이하" "$([ "$(cpn "$qq")" -le "$MAX" ] && echo 1)" "$(cpn "$qq") 코드포인트"
  check "$t: question 에 줄바꿈이 없다" "$(printf '%s' "$qq" | wc -l | tr -d ' ')" "0"
  case "$(jqv .source)" in
    원문) ok "$t: 원문 갈래" ;;
    요지|대체) check "$t: question 이 [$name] 으로 시작한다" "$(has "[$name] " "${q:0:$((${#name} + 3))}")" "1" ;;
    *) bad "$t: source 가 셋 중 하나" "$(jqv .source)" ;;
  esac
  check "$t: 선택지 라벨과 설명이 기록과 바이트 동일하고 차례도 같다" "$(json_option_lines)" "$(record_option_lines "$f")"
}

if [ "${1:-}" = "--record" ]; then
  [ -n "${2:-}" ] && [ -f "$2" ] || { printf 'usage: test-halt-question.sh --record <기록 경로>\n' >&2; exit 2; }
  render "$2"
  printf '%s\n' "$OUT"
  assert_shape "기록 재연" "$2"
  printf '\n%d passed, %d failed\n' "$passed" "$failed"
  [ "$failed" = "0" ]
  exit
fi

# --- 픽스처 -----------------------------------------------------------------------
mk() {
  # mk <파일> <스킬> <스텝> <요지|-> <질문 문면> <선택지 줄|''> <리스크|-> [질문 뒤 줄] [fence|nofence]
  local f="$WORK/$1"
  {
    printf '<!-- cc-pipeline-halt v1; writer=stage; reader=orchestrator; stage=%s; run=20990101-hq000001 -->\n' "${1%.md}"
    printf '**중단 시각**: 2099-01-01T00:00:00Z\n**스킬**: %s\n**스텝**: %s\n**분류**: gate-unanswerable\n' "$2" "$3"
    [ "$4" = "-" ] || printf '**판정 요지**: %s\n' "$4"
    printf '**질문 문면**: %s\n' "$5"
    [ -z "${8:-}" ] || printf '%s\n' "$8"
    if [ -n "$6" ]; then
      printf '**선택지**:\n%s\n' "$6"
      printf '**추천**: (없음) — 화면이 맞는지는 화면을 본 사람만 판정한다\n**추천 근거**: (없음)\n'
    fi
    [ "$7" = "-" ] || printf '**선택지 리스크**: %s\n' "$7"
    printf '**하네스 오류**: (없음)\n**관측 상세**: (없음)\n**재호출 명령**: (없음)\n**후속**: 보류 큐\n'
    [ "${9:-fence}" = "nofence" ] || printf '<!-- /cc-pipeline-halt v1 -->\n'
  } > "$f"
  printf '%s' "$f"
}

URL1='https://example.invalid/canvas/p1'
LONGQ="캔버스 $URL1 과 https://example.invalid/canvas/p2 를 확인합니다. $(for i in $(seq 1 80); do printf '화면 %d 에서 규칙 token-block 발견이 남았고 사소 발견도 함께 확인했습니다. ' "$i"; done)"
LONGQ=${LONGQ% }
VOPTS='- `승인` — 기계 검사 발견을 그대로 받아들이고 구현 승인을 씁니다
- `수정 요청` — 코멘트와 첨부가 요청한 곳만 고쳐 같은 주소에 새 버전을 발행합니다
- `거부` — 아무것도 쓰지 않고 화면 슬라이스를 묶어 둡니다
- `디자인 시스템 다시 열기` — 디자인 시스템 수정 요청으로 돌아갑니다'
VRISK='`승인` — 남은 발견이 그대로 구현에 들어갑니다 / `수정 요청` — 세 회차 안에 통과하지 못하면 남은 미반영이 보이는 새 버전이 발행됩니다 / `거부` — 화면 슬라이스가 이 런에서 착지하지 않습니다 / `디자인 시스템 다시 열기` — 다른 문서의 구현 승인이 무효가 됩니다'

# --- 1. 옛 형식 긴 기록 -----------------------------------------------------------
check "1: 픽스처 질문 문면이 2,085 코드포인트 이상" "$([ "$(cpn "$LONGQ")" -ge 2085 ] && echo 1)" "1"
mkdir -p "$WORK/c1"
F1=$(mk 'c1/S2P#5.md' visual-publish-unattended '시각-판정 — 판 5' - "$LONGQ" "$VOPTS" "$VRISK")
render "$F1"
assert_shape "1" "$F1"
Q1=$(jqv .question)
check "1: 런 밖 기록의 question 은 확인 불가 계정 줄 머리로 시작한다" "$(has "$HEAD_OUT · [S2P#5] " "$Q1")" "1"
Q1=${Q1#"$HEAD_OUT · "}
check "1: source 가 대체" "$(jqv .source)" "대체"
check "1: 머리 뒤는 [S2P#5] 로 시작한다" "${Q1:0:8}" "[S2P#5] "
check "1: 시각-판정 대체 문장을 담는다" "$(has '캔버스의 화면을 구현 기준으로 승인할지 판정합니다' "$Q1")" "1"
check "1: 첫 주소를 담는다" "$(has "— 주소: $URL1 " "$Q1")" "1"
check "1: 둘째 주소는 담지 않는다" "$(has 'canvas/p2' "$Q1")" "0"
check "1: header 는 기록 이름" "$(jqv .header)" "S2P#5"
want_pv=$(printf '%s\n' '남은 발견이 그대로 구현에 들어갑니다' '세 회차 안에 통과하지 못하면 남은 미반영이 보이는 새 버전이 발행됩니다' '화면 슬라이스가 이 런에서 착지하지 않습니다' '다른 문서의 구현 승인이 무효가 됩니다')
check "1: 각 preview 가 그 라벨의 리스크 조각과 같다" "$(jqv '.options[].preview')" "$want_pv"
B1=$(jqv .body)
check "1: 본문에 추천 근거 줄이 있다" "$(printf '%s\n' "$B1" | grep -cxF '**추천 근거**: (없음)')" "1"
check "1: 본문에 추천 줄이 있다" "$(printf '%s\n' "$B1" | grep -cxF '**추천**: (없음) — 화면이 맞는지는 화면을 본 사람만 판정한다')" "1"
check "1: 본문 첫 부분은 계정 줄" "$(printf '%s\n' "$B1" | sed -n '1p')" "$HEAD_OUT"
check "1: 계정 줄 다음 부분은 도우미가 만든 판정 요지" "$(printf '%s\n' "$B1" | sed -n '3p')" "**판정 요지**(기록에 없어 좌석 도우미가 만든 문장): 캔버스의 화면을 구현 기준으로 승인할지 판정합니다 — 주소: $URL1"
P1=$(qpart)
truthy "1: 본문의 질문 원문 부분이 두 문단 이상" "$([ "$(printf '%s\n' "$P1" | grep -c .)" -ge 2 ] && echo 1)" "$(printf '%s\n' "$P1" | grep -c .) 문단"
check "1: 공백을 지운 원문 부분이 공백을 지운 질문 문면과 같다" "$(nows "$P1")" "$(nows "$LONGQ")"
check "1: 본문의 리스크는 라벨마다 한 줄" "$(printf '%s\n' "$B1" | grep -c '^- `[^`]*` — ')" "4"
check "1: 본문 끝은 기록의 절대 경로" "$(printf '%s\n' "$B1" | tail -1)" "기록: $F1"

# --- 2. 새 형식 긴 기록 -----------------------------------------------------------
GIST150=$(printf '판정 요지 문장%.0s' $(seq 1 18))
GIST150="${GIST150}가나다라마바"
check "2: 픽스처 요지는 150 코드포인트" "$(cpn "$GIST150")" "150"
mkdir -p "$WORK/c2"
F2=$(mk 'c2/S2P#5.md' visual-publish-unattended '시각-판정' "$GIST150" "$LONGQ" "$VOPTS" "$VRISK")
render "$F2"
assert_shape "2" "$F2"
# 계정 줄 머리(43)와 ` · ` 가 예산을 154 로 줄이므로 `[S2P#5] <요지>`(158)는 잘린다.
Q2=$(jqv .question)
check "2: question 은 200 코드포인트를 꽉 채운다" "$(cpn "$Q2")" "200"
check "2: question 은 계정 줄 머리 다음 [S2P#5] <요지> 로 시작한다" "$(has "$HEAD_OUT · [S2P#5] 판정 요지 문장" "$Q2")" "1"
Q2=${Q2#"$HEAD_OUT · "}; Q2=${Q2%"$MORE"}
FULL2="[S2P#5] $GIST150"
PRE2=0; [ -n "$Q2" ] && [ "${FULL2#"$Q2"}" != "$FULL2" ] && PRE2=1
check "2: 머리 뒤는 [S2P#5] <요지> 의 앞부분이고 끝이 $MORE" "$PRE2/$(has "$MORE" "$(jqv .question)")" "1/1"
check "2: source 가 요지" "$(jqv .source)" "요지"
check "2: 계정 줄 다음 부분은 기록의 요지 줄" "$(jqv .body | sed -n '3p')" "**판정 요지**: $GIST150"

# --- 3. 너무 긴 요지 --------------------------------------------------------------
GIST250=$(printf '가나다라마바사아자차%.0s' $(seq 1 25))
mkdir -p "$WORK/c3"
F3=$(mk 'c3/S2P#5.md' visual-publish-unattended '시각-판정' "$GIST250" "$LONGQ" "$VOPTS" "$VRISK")
render "$F3"
Q3=$(jqv .question)
truthy "3: question 이 상한 이하" "$([ "$(cpn "$Q3")" -le "$MAX" ] && echo 1)" "$(cpn "$Q3")"
check "3: 끝이 $MORE" "$(has "$MORE" "${Q3: -${#MORE}}")" "1"
check "3: 계정 줄 다음 부분에 요지 전체가 있다" "$(jqv .body | sed -n '3p')" "**판정 요지**: $GIST250"

# --- 4. 짧은 한 줄 기록 -----------------------------------------------------------
SHORTQ='짧은 질문입니다 — 계속할까요?'
F4=$(mk 'S4#1.md' implement-unattended 'Step 3 검사' - "$SHORTQ" '- `계속` — 다음 단계로 갑니다
- `중단` — 세그먼트를 park 합니다' '`계속` — 시간이 듭니다 / `중단` — 일이 빠집니다')
render "$F4"
assert_shape "4" "$F4"
check "4: question 이 질문 문면과 바이트 동일" "$(jqv .question)" "$SHORTQ"
check "4: source 가 원문" "$(jqv .source)" "원문"
check "4: 본문에 질문 원문 부분이 없다" "$(has '**질문 원문**' "$(jqv .body)")" "0"
check "4: 본문에 판정 요지 줄이 없다" "$(has '판정 요지' "$(jqv .body)")" "0"

# --- 5. 짧은 여러 줄 기록 (결정 수거 꼴) -------------------------------------------
F5=$(mk 'S5#1.md' implement-unattended 'Step 3 검사' - '두 항목을 닫습니다.
- 「갑」 — 추천 답: 하나
- 「을」 —   추천 답: 둘

답은 첨부에 적습니다.' '- `계속` — 다음 단계로 갑니다
- `중단` — 세그먼트를 park 합니다' -)
render "$F5"
check "5: question 이 접은 질문 문면" "$(jqv .question)" "두 항목을 닫습니다. - 「갑」 — 추천 답: 하나 - 「을」 — 추천 답: 둘 답은 첨부에 적습니다."
check "5: source 가 원문" "$(jqv .source)" "원문"
check "5: 본문의 질문 원문 부분이 줄마다 문단이다" "$(qpart)" "두 항목을 닫습니다.
- 「갑」 — 추천 답: 하나
- 「을」 — 추천 답: 둘
답은 첨부에 적습니다."
check "5: 문단 사이는 빈 줄" "$(has "추천 답: 하나"$'\n\n'"- 「을」" "$(jqv .body)")" "1"

# --- 6. 다른 스킬의 긴 기록 -------------------------------------------------------
F6=$(mk 'S6#2.md' implement-unattended 'Step 3 게이트 도달' - "$LONGQ" '- `계속` — 다음 단계로 갑니다
- `중단` — 세그먼트를 park 합니다' -)
render "$F6"
assert_shape "6" "$F6"
check "6: 일반 대체 문장이 스킬과 스텝을 담는다" "$(has '[S6#2] implement-unattended 의 Step 3 게이트 도달 정지에 답합니다' "$(jqv .question)")" "1"

# --- 7. 선택지 없는 기록 ----------------------------------------------------------
F7=$(mk 'S7#1.md' implement-unattended 'Step 3 검사' - "$LONGQ" '' -)
render "$F7"
check "7: 종료 코드 0" "$rc" "0"
check "7: options 가 빈 목록" "$(jqv '.options | length')" "0"

# --- 8. 닫는 울타리 없는 기록 ------------------------------------------------------
F8=$(mk 'S8#1.md' implement-unattended 'Step 3 검사' - "$SHORTQ" '- `계속` — 갑니다' - '' nofence)
render "$F8"
check "8: 닫는 울타리가 없으면 종료 코드 3" "$rc" "3"
F8b="$WORK/S8#2.md"
printf '**스킬**: x\n**선택지**:\n- `계속` — 갑니다\n<!-- /cc-pipeline-halt v1 -->\n' > "$F8b"
render "$F8b"
check "8: 질문 문면이 없으면 종료 코드 3" "$rc" "3"
OUT=$(bash "$HQ" render 2>/dev/null); rc=$?
check "8: 인자 오류는 종료 코드 2" "$rc" "2"
render "$WORK/없는기록.md"
check "8: 없는 기록은 종료 코드 2" "$rc" "2"

# --- 9. --record 모드 -------------------------------------------------------------
OUT9=$(bash "$0" --record "$F1" 2>&1); rc=$?
check "9: --record 모드가 1 의 기록에서 통과한다" "$rc" "0"
check "9: --record 모드가 렌더 결과를 낸다" "$(printf '%s\n' "$OUT9" | grep -c '"source": "대체"')" "1"

# --- 10. 결정 수거 긴 기록 --------------------------------------------------------
DQ="구현 전 결정 항목 세 개가 열려 있습니다.$(printf '\n- 「항목 %s 의 표제」 — 추천 답: 이 항목은 기존 규약대로 닫습니다. 근거가 되는 문장이 설계 문서에 이미 있습니다 · 추천 근거: 설계 문서 · 닿는 슬라이스: A' 1 2 3)
답은 첨부 decision-collect-0123456789ab.answer.md 에 적습니다 — 표제마다 한 줄로 옮기고 그 아래에 결정을 적습니다."
F10=$(mk 'decision-collect-0123456789ab.md' autopilot-router-shift '결정 수거 — 구현 전 결정' - "$DQ" '- `추천대로 확정` — 추천 답으로 닫습니다
- `항목별로 답함` — 첨부의 결정으로 닫습니다' - '**미결 결정 항목**: 「### 항목 1 의 표제」, 「### 항목 2 의 표제」, 「### 항목 3 의 표제」')
render "$F10"
assert_shape "10" "$F10"
Q10=$(jqv .question)
check "10: 결정 수거 대체 문장" "$(has '구현 전 결정 항목 3개를 어떻게 닫을지 판정합니다' "$Q10")" "1"
check "10: header 는 앞 12 코드포인트" "$(jqv .header)" "decision-col"
P10=$(qpart)
truthy "10: 원문 문단 수가 질문 블록 줄 수 이상" "$([ "$(printf '%s\n' "$P10" | grep -c .)" -ge 5 ] && echo 1)" "$(printf '%s\n' "$P10" | grep -c .)"
check "10: 공백을 지운 원문 부분이 공백을 지운 질문 문면과 같다" "$(nows "$P10")" "$(nows "$DQ")"

# --- 11. 교대 정지 긴 기록 --------------------------------------------------------
mkdir -p "$WORK/shift"
F11=$(mk 'shift/S13#1.md' autopilot-router-shift '교대 정지 — 병합 거절' - "$LONGQ" '- `계속` — 다음 단계로 갑니다
- `중단` — 세그먼트를 park 합니다' -)
render "$F11"
assert_shape "11" "$F11"
check "11: 대체 문장이 스텝의 자리를 담는다" "$(has '[S13#1] 병합 거절 교대 정지를 어떻게 처리할지 판정합니다' "$(jqv .question)")" "1"

# --- 12. **확인**: 줄이 있는 기록 --------------------------------------------------
CONF='**확인**: 확인 대기 — 문서 docs/a.md
**확인**: 사람 승인 — 문서 docs/b.md'
F12=$(mk 'S2P#9.md' visual-publish-unattended '디자인-시스템-판정 — 수정 2회' - "$LONGQ 확인 형식 오류입니다." '- `승인` — 이 디자인 시스템을 씁니다
- `거부` — 멈춥니다' - "$CONF")
render "$F12"
B12=$(jqv .body)
check "12: 디자인 시스템 대체 문장(수정 회차 포함 스텝)" "$(has '디자인 시스템(팔레트와 토큰)을 승인할지 판정합니다' "$(jqv .question)")" "1"
check "12: 질문 뒤 인용 줄 머리가 있다" "$(printf '%s\n' "$B12" | grep -cxF '**질문 뒤 인용 줄**')" "1"
check "12: 확인 줄이 바이트 그대로 있다" "$(printf '%s\n' "$B12" | grep -F '**확인**: ')" "$CONF"
check "12: 공백을 지운 원문 부분은 여전히 질문 문면과 같다" "$(nows "$(qpart)")" "$(nows "$LONGQ 확인 형식 오류입니다.")"

# --- 13. 주소 끝 규칙 --------------------------------------------------------------
n=0
for tail in ')' '」' '.' '로' ',)' '`'; do
  n=$((n + 1))
  F13=$(mk "S13#$n.md" implement-unattended 'Step 3 검사' - "주소 「https://example.invalid/x$n$tail 를 봅니다. $LONGQ" '- `계속` — 갑니다
- `중단` — 멈춥니다' -)
  render "$F13"
  check "13: 주소 뒤 '$tail' 앞에서 주소가 끝난다" "$(has "— 주소: https://example.invalid/x$n (원문은 위 본문)" "$(jqv .question)")" "1"
done

# --- 14. 라벨이 아닌 조각이 있는 리스크 줄 ----------------------------------------
BADRISK='맨 부분 / `계속` — 시간이 듭니다 / `중단` — 일이 빠집니다'
F14=$(mk 'S14#1.md' implement-unattended 'Step 3 검사' - "$LONGQ" '- `계속` — 갑니다
- `중단` — 멈춥니다' "$BADRISK")
render "$F14"
check "14: preview 가 하나도 없다" "$(jqv '[.options[] | select(has("preview"))] | length')" "0"
check "14: 본문에 기록의 리스크 줄이 그대로 있다" "$(jqv .body | grep -cxF "**선택지 리스크**: $BADRISK")" "1"
F14b=$(mk 'S14#2.md' implement-unattended 'Step 3 검사' - "$LONGQ" '- `계속` — 갑니다
- `중단` — 멈춥니다' '`계속` — 시간이 듭니다 / `없는 라벨` — 일이 빠집니다')
render "$F14b"
check "14: 선택지에 없는 라벨 조각도 나눌 수 없는 줄이다" "$(jqv '[.options[] | select(has("preview"))] | length')" "0"
F14c=$(mk 'S14#3.md' implement-unattended 'Step 3 검사' - "$LONGQ" '- `계속` — 갑니다
- `중단` — 멈춥니다' '`계속` — 시간이 듭니다')
render "$F14c"
check "14: 조각이 없는 선택지에는 preview 가 없다" "$(jqv '[.options[] | has("preview")] | map(tostring) | join(" ")')" "true false"

# --- 15. 빈 요지와 중복 요지 -------------------------------------------------------
F15=$(mk 'S15#1.md' implement-unattended 'Step 3 검사' '   ' "$LONGQ" '- `계속` — 갑니다
- `중단` — 멈춥니다' -)
render "$F15"
check "15: 빈 요지면 source 가 대체" "$(jqv .source)" "대체"
F15b=$(mk 'S15#2.md' implement-unattended 'Step 3 검사' '첫 요지입니다
**판정 요지**: 둘째 요지입니다' "$LONGQ" '- `계속` — 갑니다
- `중단` — 멈춥니다' -)
render "$F15b"
check "15: 요지 줄이 둘이면 첫 줄이 쓰인다" "$(jqv .question)" "[S15#2] 첫 요지입니다"

# --- 16. 대체 문장 자름 ------------------------------------------------------------
BAN=$(printf 'ban-candidate-%.0s' $(seq 1 20))
F16=$(mk 'S2P#7.md' visual-publish-unattended '금지-후보' - "$LONGQ" '- `승인` — 넣습니다
- `거절` — 뺍니다
- `나중에` — 남깁니다' - "**금지 후보**: $BAN")
render "$F16"
Q16=$(jqv .question)
truthy "16: 긴 금지 후보 id 로도 question 이 상한 이하" "$([ "$(cpn "$Q16")" -le "$MAX" ] && echo 1)" "$(cpn "$Q16")"
check "16: 끝이 $MORE" "$(has "$MORE" "${Q16: -${#MORE}}")" "1"
check "16: 금지 후보 대체 문장의 머리" "$(has '[S2P#7] 금지 후보 ban-candidate-' "$Q16")" "1"

# --- 17. --approval: 시각 승인의 id 를 header 에 싣는다 ----------------------------
# 같은 기록을 인자 없이 렌더한 결과와 header 만 달라야 한다. 12 코드포인트를 넘는 id 는
# header 를 바꾸지 않는다.
render "$F16"
BASE17=$(printf '%s' "$OUT" | jq -cS 'del(.header)')
OUT=$(bash "$HQ" render --record "$F16" --approval vis-0a1b2c3d 2>"$WORK/err"); rc=$?
check "17: --approval 종료 코드" "$rc" "0"
check "17: header 가 승인 id" "$(jqv .header)" "vis-0a1b2c3d"
check "17: header 밖의 필드는 그대로" "$(printf '%s' "$OUT" | jq -cS 'del(.header)')" "$BASE17"
OUT=$(bash "$HQ" render --record "$F16" --approval visual-0a1b2c3d 2>"$WORK/err"); rc=$?
check "17: 긴 id 종료 코드" "$rc" "0"
check "17: 12 코드포인트를 넘는 id 는 header 를 바꾸지 않는다" "$(jqv .header)" "S2P#7"

# --- 18. 자동 답 거부 사유: 원장의 auto-refused 행을 본문 맨 앞에 싣는다 --------------
# 런 디렉터리는 기록 경로에서 찾는다(halt/ 의 부모, halt/shift/ 의 조부모). 원장은 그
# 디렉터리의 ledger-path 가 가리킨다. 행이 없으면 본문은 행이 없던 때와 바이트로 같다.
RID18=20990101-hq000018
RD18="$WORK/run/$RID18"
mkdir -p "$RD18/halt/shift"
L18="$WORK/ledger-18.md"
printf '# 파이프라인 런 보고서 — %s\n\n' "$RID18" > "$L18"
printf '%s\n' "$L18" > "$RD18/ledger-path"
LADDER_OPTS='- `잔여로 두고 동결` — 남은 항목을 구현 시 검증으로 두고 설계를 동결합니다
- `골격 재검토` — 동결하지 않고 골격을 다시 봅니다'
F18=$(mk "run/$RID18/halt/D1#1.md" design-discuss-unattended 'Step 7U / ladder-unsettled' - "$LONGQ" "$LADDER_OPTS" -)
render "$F18"
Q18=$(jqv .question); B18=$(jqv .body)
WHY18='R1 is not an item of the design document still at `구현 시 검증`: 기록'
printf -- '- `auto-refused` | 대상=cc | 세그먼트=D9 | 중단 기록=/%s/halt/D9#1.md | 답한 주체=좌석 | 추천=잔여로 두고 동결 | 사유=다른 기록의 사유 | 관측=2099-01-01T00:00:00Z | prev=x\n' "$RID18" >> "$L18"
render "$F18"
check "18: 다른 기록의 행은 본문을 바꾸지 않는다" "$(jqv .body)" "$B18"
printf -- '- `auto-refused` | 대상=cc | 세그먼트=D1 | 중단 기록=/%s/halt/D1#1.md | 답한 주체=좌석 | 추천=잔여로 두고 동결 | 사유=%s | 관측=2099-01-01T00:00:00Z | prev=x\n' "$RID18" "$WHY18" >> "$L18"
render "$F18"
check "18: 행이 있어도 종료 코드 0" "$rc" "0"
check "18: 행이 있으면 본문의 첫 부분이 좌석 거부 사유 문장이다" "$(jqv .body | sed -n '1p')" "좌석이 추천 \`잔여로 두고 동결\` 을 고르지 않은 이유: $WHY18"
check "18: 그 뒤는 행이 없던 때의 본문과 바이트로 같다" "$(jqv .body)" "좌석이 추천 \`잔여로 두고 동결\` 을 고르지 않은 이유: $WHY18"$'\n\n'"$B18"
check "18: question 은 행이 있어도 같다" "$(jqv .question)" "$Q18"
F18s=$(mk "run/$RID18/halt/shift/D2#1.md" design-solo-unattended 'Step 7U / ladder-unsettled' - "$SHORTQ" "$LADDER_OPTS" -)
render "$F18s"
B18s=$(jqv .body)
printf -- '- `auto-refused` | 대상=cc | 세그먼트=D2 | 중단 기록=/%s/halt/shift/D2#1.md | 답한 주체=스테이지 | 추천=잔여로 두고 동결 | 사유=R2 reads 미분류 | 관측=2099-01-01T00:00:00Z | prev=x\n' "$RID18" >> "$L18"
render "$F18s"
check "18: halt/shift/ 아래 기록도 런 디렉터리를 찾아 스테이지 거부 사유를 싣는다" "$(jqv .body)" "스테이지가 추천 \`잔여로 두고 동결\` 을 스스로 답하지 못한 이유: R2 reads 미분류"$'\n\n'"$B18s"
rm -f "$RD18/ledger-path"
render "$F18"
check "18: ledger-path 가 없으면 본문은 행이 없던 때와 같다" "$(jqv .body)" "$B18"

# --- 19. form: 질문지 입력 -----------------------------------------------------------
# 좌석이 S2P 사람 전용 기록을 질문지로 물을 때 넘기는 입력이다. 질문 문면·머리·선택지의
# 라벨과 설명은 render 와 바이트로 같고, preview 와 recommended 는 없다.
form() { OUT=$(bash "$HQ" form --record "$@" 2>"$WORK/err"); rc=$?; }
render "$F16"
R19=$OUT
form "$F16" --approval vis-0a1b2c3d
check "19: form 종료 코드" "$rc" "0"
check "19: 질문은 하나" "$(jqv '.questions | length')" "1"
check "19: title 은 [기록 이름] 승인 질문" "$(jqv .title)" "[S2P#7] 승인 질문"
check "19: id·kind·allowOther·allowNote" "$(jqv '.questions[0] | [.id, .kind, (.allowOther | tostring), (.allowNote | tostring)] | join(" ")')" "answer single false true"
check "19: --approval 이 있으면 header 가 승인 id" "$(jqv '.questions[0].header')" "vis-0a1b2c3d"
check "19: question 이 render 와 바이트 동일" "$(jqv '.questions[0].question')" "$(printf '%s' "$R19" | jq -r .question)"
check "19: 선택지 라벨·설명이 render 와 바이트 동일" "$(printf '%s' "$OUT" | jq -c '.questions[0].options')" "$(printf '%s' "$R19" | jq -c '[.options[] | {label, description}]')"
check "19: preview 가 없다" "$(jqv '[.questions[0].options[] | select(has("preview"))] | length')" "0"
check "19: recommended 가 없다" "$(jqv '.questions[0] | has("recommended")')" "false"
check "19: 질문 밖 키는 title·questions 뿐" "$(jqv '[keys[]] | join(" ")')" "questions title"
form "$F1"
check "19: preview 가 있는 기록에서도 preview 를 뺀다" "$(jqv '[.questions[0].options[] | select(has("preview"))] | length')" "0"
check "19: --approval 이 없으면 header 는 기록 이름" "$(jqv '.questions[0].header')" "S2P#5"
form "$F16" --approval visual-0a1b2c3d
check "19: 12 코드포인트를 넘는 id 는 header 를 바꾸지 않는다" "$(jqv '.questions[0].header')" "S2P#7"
F19=$(mk 'S2P-아주-긴-기록-이름-가나다라마바사아자차카타파하-0123456789.md' visual-publish-unattended '시각-판정' - "$SHORTQ" '- `승인` — 씁니다
- `거부` — 멈춥니다' -)
form "$F19"
T19=$(jqv .title)
check "19: title 은 40 코드포인트에서 자른다" "$(cpn "$T19")" "40"
check "19: 자른 title 은 [기록 이름 의 머리" "$(has '[S2P-아주-긴-기록-이름-' "$T19")" "1"
form "$F8"
check "19: 닫는 울타리가 없으면 form 도 종료 코드 3" "$rc" "3"
OUT=$(bash "$HQ" form --record 2>/dev/null); rc=$?
check "19: form 인자 오류는 종료 코드 2" "$rc" "2"
OUT=$(bash "$HQ" form --record "$F16" --bogus x 2>/dev/null); rc=$?
check "19: form 넷째 인자가 --approval 이 아니면 종료 코드 2" "$rc" "2"

# --- 20. form: 어긋남 예외 후보의 둘째 질문 -----------------------------------------
# 시각-판정 기록이 어긋남 예외 후보를 하나 이상 싣고 첫 질문이 승인을 내면, 승인을 골랐을
# 때만 보이는 다중 선택 질문이 붙는다. 후보 줄은 질문 문면에 섞이지 않는다.
XC1='화면은 저장 단추를 오른쪽 위에 둔다'
XC2='목록 머리는 「주문 — 최근 30일」 로 쓴다'
XCAND="**어긋남 예외 후보**:
- 줄 3 — $XC1
- 줄 7 — $XC2"
mkdir -p "$WORK/c20"
F20=$(mk 'c20/S2P#9.md' visual-publish-unattended '시각-판정 — 판 2' - "$SHORTQ" "$VOPTS" "$VRISK" "$XCAND")
form "$F20"
check "20: form 종료 코드" "$rc" "0"
check "20: 질문은 둘" "$(jqv '.questions | length')" "2"
check "20: 둘째 질문의 id·kind·header·allowOther·allowNote" "$(jqv '.questions[1] | [.id, .kind, .header, (.allowOther | tostring), (.allowNote | tostring)] | join(" ")')" "exceptions multi 예외 줄 false false"
check "20: 둘째 질문 문면" "$(jqv '.questions[1].question')" "문서대로 둘 줄을 고르세요. 고르지 않은 줄은 화면 문면으로 설계 문서에 반영됩니다."
check "20: 둘째 질문은 승인을 골랐을 때만 보인다" "$(printf '%s' "$OUT" | jq -c '.questions[1].when')" '{"id":"answer","selected":["승인"]}'
check "20: 선택지 라벨은 줄 차례대로이고 마지막이 고를 줄 없음" "$(jqv '[.questions[1].options[].label] | join("|")')" "줄 3|줄 7|고를 줄 없음"
check "20: 후보 설명은 줄 축자" "$(jqv '.questions[1].options[0:2][].description')" "$XC1"$'\n'"$XC2"
check "20: recommended 가 없다" "$(jqv '.questions[1] | has("recommended")')" "false"
check "20: 후보 줄은 첫 질문 문면에 섞이지 않는다" "$(has '저장 단추' "$(jqv '.questions[0].question')")" "0"
render "$F20"
check "20: render 의 질문 문면에도 후보 줄이 없다" "$(has '저장 단추' "$(jqv .question)")" "0"
check "20: 첫 질문 선택지는 기록과 같다" "$(jqv '.options | length')" "4"
F20n=$(mk 'c20/S2P#10.md' visual-publish-unattended '시각-판정 — 판 2' - "$SHORTQ" "$VOPTS" "$VRISK" '**어긋남 예외 후보**: 없음')
form "$F20n"
check "20: 후보가 없음이면 질문은 하나" "$(jqv '.questions | length')" "1"
form "$F16"
check "20: 후보 필드가 없으면 질문은 하나" "$(jqv '.questions | length')" "1"
F20r=$(mk 'c20/S2P#11.md' visual-publish-unattended '시각-판정 — 판 2' - "$SHORTQ" '- `수정 요청` — 요청한 곳만 고칩니다
- `거부` — 멈춥니다' - "$XCAND")
form "$F20r"
check "20: 첫 질문에 승인이 없으면 질문은 하나" "$(jqv '.questions | length')" "1"

# --- 21. park 귀결: 원장의 park 귀결 행이 park 선택지 설명 끝에 고정 문장을 붙인다 ------
# 이 기록을 이름 대는 마지막 park 귀결 행의 기록 다이제스트가 지금 기록의 sha256 이고
# park 라벨이 있을 때만, 그 라벨의 선택지 설명 끝에만 붙는다. 그 밖에는 출력과 종료 코드가
# 행이 없던 때와 바이트로 같다.
RID21=20990101-hq000021
RD21="$WORK/run/$RID21"
mkdir -p "$RD21/halt"
L21="$WORK/ledger-21.md"
printf '# 파이프라인 런 보고서 — %s\n\n' "$RID21" > "$L21"
printf '%s\n' "$L21" > "$RD21/ledger-path"
PARK_OPTS='- `구현 재파견` — 같은 계획으로 구현 스테이지를 다시 보냅니다
- `세그먼트 park` — 이 세그먼트를 이 런에서 내려놓습니다'
F21=$(mk "run/$RID21/halt/P1#1.md" implement-unattended 'Step 3 검사' - "$SHORTQ" "$PARK_OPTS" -)
render "$F21"
BASE21=$OUT; RC21=$rc
check "21: 행이 없으면 선택지는 기록과 바이트 동일" "$rc/$(json_option_lines)" "0/$(record_option_lines "$F21")"
DIG21=$(shasum -a 256 "$F21" | cut -d' ' -f1)
SENT21='이 답은 종료 절 C1·C2 을 이 답을 근거로 불가능으로 정산하는 데까지 동의한다 — 런은 무효화로 끝난다'
pk_row() {  # pk_row <다이제스트> [park 라벨] — one park 귀결 row naming F21
  printf -- '- `park 귀결` | 교대=1 | 대상=cc | 세그먼트=P1 | 중단 기록=%s | 기록 다이제스트=%s | 절=C1,C2%s | prev=x\n' \
    "$F21" "$1" "${2:+ | park 라벨=$2}" >> "$L21"
}
pk_row 0000000000000000000000000000000000000000000000000000000000000000 '세그먼트 park'
render "$F21"
check "21: 다이제스트가 다른 행이면 출력과 종료 코드가 행이 없던 때와 같다" "$rc/$OUT" "$RC21/$BASE21"
pk_row "$DIG21"
render "$F21"
check "21: park 라벨이 없는 행이면 출력과 종료 코드가 행이 없던 때와 같다" "$rc/$OUT" "$RC21/$BASE21"
pk_row "$DIG21" '세그먼트 park'
render "$F21"
check "21: 같은 다이제스트와 park 라벨의 행이면 그 선택지 설명 끝에 고정 문장이 붙는다" \
  "$rc/$(jqv '.options[1].description')" "0/이 세그먼트를 이 런에서 내려놓습니다. $SENT21"
check "21: 다른 선택지의 설명은 그대로다" "$(jqv '.options[0].description')" "같은 계획으로 구현 스테이지를 다시 보냅니다"
check "21: question 과 body 는 그대로다" \
  "$(printf '%s' "$OUT" | jq -cS 'del(.options)')" "$(printf '%s' "$BASE21" | jq -cS 'del(.options)')"
mkdir -p "$WORK/bin21"
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin21/shasum"
chmod +x "$WORK/bin21/shasum"
OUT=$(PATH="$WORK/bin21:$PATH" bash "$HQ" render --record "$F21" 2>"$WORK/err"); rc=$?
check "21: 실패하는 shasum 이 PATH 앞에 있으면 출력과 종료 코드가 행이 없던 때와 같다" "$rc/$OUT" "$RC21/$BASE21"

# --- 22. 캔버스 계정 줄: 캔버스 기록은 질문 문면과 무관하게 계정 줄로 시작한다 ------------
# 도우미는 기록 경로만으로 설계 문서를 찾는다 — 런 디렉터리(halt/ 의 부모)의 ledger-path 가
# 가리키는 원장, 그 옆의 <런 id>.plan.md 매니페스트, 머리의 origin-worktree= 로 구한 베이스,
# `## 요소` 의 `**설계 문서**`. 계정 줄은 그 문서로 visual-config.sh owner 를 부른 첫 줄이다.
DR22="$WORK/drepo22"
mkdir -p "$DR22/docs"
(cd "$DR22" && git init -q)
DRP22=$(cd "$DR22" && pwd -P)
LONGNAME=$(printf 'long-design-name-%.0s' $(seq 1 9))
printf '# 설계\n' > "$DR22/docs/feature.md"
printf '# 설계\n' > "$DR22/docs/$LONGNAME.md"
ACCT22="$DRP22/docs/visual-account/docs-feature.md"
OWNER22='canvas.owner@example.invalid'
write_acct22() { # <record path> <owner-doc> <account>
  mkdir -p "$(dirname "$1")"
  { printf '<!-- cc-visual-account v1; writer=visual-config.sh|gate; reader=visual-config.sh,gate.sh,visual,visual-publish-unattended; owner-doc=%s -->\n' "$2"
    printf '**계정**: %s\n**출처**: 발행 · 2099-01-01T00:00:00Z\n' "$3"; } > "$1"
}
write_acct22 "$ACCT22" docs/feature.md "$OWNER22"
mkrun() { # mkrun <런 id> <설계 문서 값> [noledger] — 런 디렉터리와 원장·매니페스트를 만들고 런 디렉터리를 낸다
  local rd="$WORK/run/$1" pr="$WORK/pipeline-run-$1"
  mkdir -p "$rd/halt" "$pr"
  printf '# 파이프라인 런 보고서 — %s\n\n' "$1" > "$pr/$1.md"
  printf '# 파이프라인 런 매니페스트 — %s\n<!-- cc-run-manifest v1; writer=autopilot; reader=orchestrator; run-id=%s;\n     origin-worktree=%s;\n     NOT a design doc -->\n\n## 요소\n**설계 문서**: %s\n**리뷰 대상**: (없음)\n' \
    "$1" "$1" "$DR22" "$2" > "$pr/$1.plan.md"
  [ "${3:-}" = noledger ] || printf '%s\n' "$pr/$1.md" > "$rd/ledger-path"
  printf '%s' "$rd"
}
RID22=20990101-hq000022
RD22=$(mkrun "$RID22" docs/feature.md)
Q22='캔버스의 화면을 보고 승인할지 답합니다'
F22=$(mk "run/$RID22/halt/S2P#3.md" visual-publish-unattended '시각-판정 — 판 1' - "$Q22" "$VOPTS" "$VRISK")
check "22: 픽스처 질문 문면에 계정이 없다" "$(has '계정' "$Q22")/$(has '@' "$Q22")" "0/0"
render "$F22"
assert_shape "22" "$F22"
check "22: 본문 첫 부분이 계정 줄" "$(jqv .body | sed -n '1p')" "캔버스 계정: $OWNER22"
check "22: question 이 <계정 줄> · <질문> 이다" "$(jqv .question)" "캔버스 계정: $OWNER22 · $Q22"
check "22: 줄어든 예산에도 질문이 들면 source 는 원문" "$(jqv .source)" "원문"
form "$F22"
check "22: 질문지의 질문도 계정 줄로 시작한다" "$(jqv '.questions[0].question')" "캔버스 계정: $OWNER22 · $Q22"
check "22: 질문지 title 은 그대로" "$(jqv .title)" "[S2P#3] 승인 질문"
printf '%s\n' '<!-- cc-visual-lane v1; writer=gate; reader=run.sh,visual-config.sh,visual-publish-unattended -->' \
  '**레인**: u7' "**계정**: $OWNER22" > "$RD22/visual-lane"
render "$F22"
check "22: 런 지역 이관 기록의 같은 계정이면 레인이 붙는다" "$(jqv .body | sed -n '1p')" "캔버스 계정: $OWNER22 (레인 u7)"
check "22: 레인이 붙은 question" "$(jqv .question)" "캔버스 계정: $OWNER22 (레인 u7) · $Q22"
rm -f "$RD22/visual-lane"
for st in '디자인-시스템-판정' '발행-실패 — 회차 2'; do
  F22s=$(mk "run/$RID22/halt/S2P#4.md" visual-publish-unattended "$st" - "$Q22" "$VOPTS" -)
  render "$F22s"
  check "22: $st 기록에도 계정 줄이 붙는다" "$(jqv .body | sed -n '1p')/$(has "캔버스 계정: $OWNER22 · " "$(jqv .question)")" "캔버스 계정: $OWNER22/1"
done
F22b=$(mk "run/$RID22/halt/S2P#5.md" visual-publish-unattended '금지-후보' - "$Q22" "$VOPTS" - '**금지 후보**: ban-x')
F22o=$(mk "run/$RID22/halt/S9#1.md" implement-unattended 'Step 3 검사' - "$Q22" "$VOPTS" -)
for f in "$F22b" "$F22o"; do
  render "$f"
  check "22: $(basename "$f") 기록에는 계정 줄이 없다" "$(has '캔버스 계정' "$OUT")/$(jqv .question)" "0/$Q22"
done
# 미지정: 계정 기록 없이 사이드카가 발행된 문서
rm -f "$ACCT22"
mkdir -p "$DRP22/docs/visual"
printf '%s\n' '# 시각 사이드카' '<!-- cc-visual v1; writer=visual; owner-doc=docs/feature.md; reader=implement -->' \
  '**상태**: 발행됨' '' '### 화면 home' '**아티팩트**: https://example.invalid/canvas/p1' > "$DRP22/docs/visual/docs-feature.md"
render "$F22"
check "22: 발행됐는데 계정 기록이 없으면 확인 불가 줄" "$(jqv .body | sed -n '1p')" "캔버스 계정: 확인 불가 — 발행된 문서인데 계정 기록이 없습니다"
check "22: 확인 불가여도 질문은 그대로 낸다" "$(jqv .question)" "캔버스 계정: 확인 불가 — 발행된 문서인데 계정 기록이 없습니다 · $Q22"
write_acct22 "$ACCT22" docs/feature.md "$OWNER22"
# 실패 단계마다 자기 사유
reason_of() { render "$1"; jqv .body | sed -n '1p'; }
mkdir -p "$WORK/run/20990101-hq000023/halt"
F22m=$(mk "run/20990101-hq000023/halt/S2P#1.md" visual-publish-unattended '시각-판정' - "$Q22" "$VOPTS" -)
check "22: ledger-path 가 없으면 매니페스트를 찾지 못했다는 사유" "$(reason_of "$F22m")" "캔버스 계정: 확인 불가 — 런 매니페스트를 찾지 못했습니다"
mkrun 20990101-hq000024 '(없음)' >/dev/null
F22n=$(mk "run/20990101-hq000024/halt/S2P#1.md" visual-publish-unattended '시각-판정' - "$Q22" "$VOPTS" -)
check "22: 매니페스트에 설계 문서가 없으면 그 사유" "$(reason_of "$F22n")" "캔버스 계정: 확인 불가 — 매니페스트에 설계 문서가 없습니다"
mkrun 20990101-hq000025 docs/no-such.md >/dev/null
F22d=$(mk "run/20990101-hq000025/halt/S2P#1.md" visual-publish-unattended '시각-판정' - "$Q22" "$VOPTS" -)
check "22: 설계 문서가 없으면 그 경로를 싣는 사유" "$(reason_of "$F22d")" "캔버스 계정: 확인 불가 — 설계 문서를 찾지 못했습니다($DRP22/docs/no-such.md)"
printf '# 밖\n' > "$WORK/outside22.md"
mkrun 20990101-hq000026 "${WORK#/}/outside22.md" >/dev/null
F22g=$(mk "run/20990101-hq000026/halt/S2P#1.md" visual-publish-unattended '시각-판정' - "$Q22" "$VOPTS" -)
check "22: 계정 도우미가 실패하면 종료 코드를 싣는 사유" "$(reason_of "$F22g")" "캔버스 계정: 확인 불가 — 계정 도우미가 답하지 않았습니다(종료 코드 2)"
# 긴 사유: 긴 문서 이름의 손상된 계정 기록
ACCTL="$DRP22/docs/visual-account/docs-$LONGNAME.md"
write_acct22 "$ACCTL" docs/other.md "$OWNER22"
mkrun 20990101-hq000027 "docs/$LONGNAME.md" >/dev/null
F22l=$(mk "run/20990101-hq000027/halt/S2P#1.md" visual-publish-unattended '시각-판정' - "$LONGQ" "$VOPTS" "$VRISK")
render "$F22l"
assert_shape "22 긴 사유" "$F22l"
Q22l=$(jqv .question)
check "22: 긴 손상 사유도 본문에는 경로까지 다 있다" "$(jqv .body | sed -n '1p')" "캔버스 계정: 확인 불가 — 계정 기록을 읽지 못했습니다($ACCTL)"
check "22: 120 코드포인트를 넘는 머리는 119 에서 자르고 … 를 붙인다" "$(cpn "${Q22l%%' · '*}")/$(has '… · ' "$Q22l")" "120/1"

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = "0" ]
