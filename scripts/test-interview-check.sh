#!/usr/bin/env bash
# Test plugins/cc-cmds/orchestrator/interview-check.sh — the check the kickoff
# runs on an interview record before it freezes it.
#
# Every case writes a record into a temporary directory and calls the real
# checker, so the convention hash it compares against is the one of this tree's
# `_common/verification.md`. Cases:
#   - a record whose `**검증 규약**` line is right passes, and the hash it
#     prints equals the record's own whole-file hash;
#   - a record without that line fails;
#   - a hash that is not the convention's fails;
#   - an item with `시험:` and no `관측:` fails;
#   - `동의: 문 9` naming a question the record does not have fails;
#   - a `판정:` value outside the three fails;
#   - a record holding the visual direction alone passes;
#   - no argument exits 2;
#   - the design system check, with records under `<tmp>/docs/pipeline-run/`
#     and `--base` naming a base with or without
#     `docs/visual-system/system.md`: `레포 기존` with no file fails and names
#     the value and the path, `레포 기존` with the file passes, `claude.ai 기존`
#     with no file fails, `신규` with no file passes, `레포 기존` without
#     `--base` fails, and a record holding the visual direction alone with
#     `레포 기존` and no file fails;
#   - the reference check: a right `### 레퍼런스` block passes; a missing block,
#     a missing image, another sha256, no `--base` and a `--base` that is not a
#     directory fail; `없음` passes without either;
#   - an argument other than `--base <dir>` after the record exits 2.
# The earlier cases carry no `**디자인 시스템**` line, so they pass unchanged.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
CHECK="$repo_root/plugins/cc-cmds/orchestrator/interview-check.sh"
CONV="$repo_root/plugins/cc-cmds/skills/_common/verification.md"

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    sha256sum "$1" | awk '{print $1}'
  fi
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-interview-check.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

conv_hash=$(sha256_of "$CONV")

passed=0
failures=0

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() {
  failures=$((failures + 1))
  echo "FAIL: $1" >&2
  [[ -n "${2:-}" ]] && printf '%s\n' "$2" | sed 's/^/  | /' >&2
  return 0
}

# record <file> <verification section body> — a record with an interview whose
# `## 요구사항 문답` holds 문 1 and 문 2.
record() {
  {
    printf '%s\n' '# 파이프라인 런 인터뷰 기록 — 20990101-test' \
      '<!-- cc-run-interview v3; writer=autopilot; reader=design-discuss-unattended (driver dispatch); run-id=20990101-test;' \
      '     NOT a design doc; mechanism-local, never staged by a skill -->' \
      '' '## 과제' '시험용 과제' '' \
      '## 요구사항 문답' '### 문 1' '외부 서비스 시험을 지금 돌릴까요?' '**선택지**:' \
      '- 라벨: 돌린다' '  설명: 표본 하나를 보낸다' '- 라벨: 돌리지 않는다' '  설명: 미확인으로 남긴다' \
      '### 답 1' '돌린다' '### 문 2' '맞습니까?' '**선택지**: 없음(자유 입력)' '### 답 2' '네' '' \
      '## 확인된 요구' '**확인 문항**: 문 2' '**해야 할 것**:' '없음' '**바꾸지 않는 것**:' '없음' '**완료 기준**:' '없음' '' \
      '## 배포 형상' '**레포**: 없음' '**슬라이스 수**: 없음' '**적용 위치**: 없음' '**적용 주체**: 없음' '**실패 시 파킹**: 없음' '' \
      '## 탐색 결과' '| 없음 — 탐색하지 않음' '' \
      '## 재현 근거' '| 해당 없음 — 새 기능' '' \
      '## 검증 선결'
    printf '%s\n' "$2"
    printf '%s\n' '' '## 골격 사전 판정' '없음' '' '## 시각 방향' '없음 — 시각 단계 없음' '' \
      '## 로스터' '매니페스트 `## 인가` 의 `설계 로스터` 행을 따른다'
  } > "$1"
}

# expect <name> <file|""> <want-exit> <needle in stderr|""> [more arguments…]
# The arguments after the needle are passed to the checker after the record.
expect() {
  local name="$1" file="$2" want="$3" needle="$4" out err ec
  shift 4
  if [[ -z "$file" ]]; then
    out=$(bash "$CHECK" 2>"$tmp/err"); ec=$?
  else
    out=$(bash "$CHECK" "$file" "$@" 2>"$tmp/err"); ec=$?
  fi
  err=$(cat "$tmp/err")
  if [[ "$ec" != "$want" ]]; then
    fail "$name (exit=$ec, expected=$want)" "$out
$err"
    return
  fi
  if [[ -n "$needle" ]] && ! grep -qF -- "$needle" <<< "$err"; then
    fail "$name — 표준 오류에 「${needle}」 이 없다" "$err"
    return
  fi
  if [[ "$want" == "0" ]]; then
    if [[ "$out" != "sha256=$(sha256_of "$file")" ]]; then
      fail "$name — 출력 「${out}」 이 기록의 실제 해시와 다르다"
      return
    fi
  elif [[ -n "$out" ]]; then
    fail "$name — 실패했는데 표준 출력이 있다: $out"
    return
  fi
  pass "$name (exit=$ec)"
}

KEYLINE="**검증 규약**: _common/verification.md sha256=$conv_hash"
GOOD_ITEMS="- 전제: 외부 서비스가 표본을 받는다
  판정: 반증됨 — 표본을 거절했다
  시험: curl -X POST https://example.invalid/sample
  동의: 문 1
  관측: 403 Forbidden @2099-01-01T00:00:00Z
- 전제: 로컬 도구가 있다
  판정: 확인됨 — --version 이 1.2 를 냈다"

record "$tmp/ok.md" "$KEYLINE
$GOOD_ITEMS"
expect "맞는 기록은 통과하고 기록 해시를 낸다" "$tmp/ok.md" 0 ""

record "$tmp/ok-none.md" "$KEYLINE
| 없음 — 설계가 기대는 전제가 없다"
expect "검증 규약 줄 뒤 없음 기록은 통과한다" "$tmp/ok-none.md" 0 ""

record "$tmp/no-key.md" "$GOOD_ITEMS"
expect "흔적 줄이 없으면 실패한다" "$tmp/no-key.md" 1 "첫 줄이 **검증 규약**"

record "$tmp/bad-hash.md" "**검증 규약**: _common/verification.md sha256=$(printf '0%.0s' $(seq 1 64))
$GOOD_ITEMS"
expect "해시가 기준 판과 다르면 실패한다" "$tmp/bad-hash.md" 1 "와 다르다"

record "$tmp/no-obs.md" "$KEYLINE
- 전제: 외부 서비스가 표본을 받는다
  판정: 미확인 — 시험이 끝나지 않았다
  시험: curl -X POST https://example.invalid/sample
  동의: 문 1"
expect "시험: 만 있고 관측: 이 없으면 실패한다" "$tmp/no-obs.md" 1 "함께 있지 않다"

record "$tmp/no-question.md" "$KEYLINE
- 전제: 외부 서비스가 표본을 받는다
  판정: 확인됨 — 표본을 받았다
  시험: curl -X POST https://example.invalid/sample
  동의: 문 9
  관측: 201 Created @2099-01-01T00:00:00Z"
expect "동의: 문 9 가 없는 질문을 가리키면 실패한다" "$tmp/no-question.md" 1 "### 문 9"

record "$tmp/bad-verdict.md" "$KEYLINE
- 전제: 외부 서비스가 표본을 받는다
  판정: 아마도 — 그럴 것이다"
expect "판정 값이 셋 밖이면 실패한다" "$tmp/bad-verdict.md" 1 "판정 값이"

printf '%s\n' '# 파이프라인 런 인터뷰 기록 — 20990101-test' \
  '<!-- cc-run-interview v3; writer=autopilot; reader=design-discuss-unattended (driver dispatch); run-id=20990101-test;' \
  '     NOT a design doc; mechanism-local, never staged by a skill -->' \
  '' '## 시각 방향' '**브랜드**: 없음' > "$tmp/visual.md"
expect "시각 방향만 담은 기록은 통과한다" "$tmp/visual.md" 0 ""

expect "인자가 없으면 2 로 끝난다" "" 2 "usage"

# The design system check. Records sit under `<base>/docs/pipeline-run/` as the
# kickoff writes them; one base holds `docs/visual-system/system.md`, the other
# does not.
base_with="$tmp/base-with"
base_without="$tmp/base-without"
mkdir -p "$base_with/docs/pipeline-run" "$base_with/docs/visual-system" "$base_without/docs/pipeline-run"
printf '%s\n' '<!-- cc-visual-system v1; owner-repo=/srv/repo -->' '# 디자인 시스템' > "$base_with/docs/visual-system/system.md"

# ds_record <file> <design system value> — a record with an interview whose
# `## 시각 방향` carries that value.
ds_record() {
  record "$1" "$KEYLINE
$GOOD_ITEMS"
  awk -v v="$2" '
    $0 == "## 시각 방향" { print; print "**브랜드**: 없음"; print "**디자인 시스템**: " v; skip = 1; next }
    skip && /^## / { skip = 0; print ""; print; next }
    skip { next }
    { print }
  ' "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

ds_record "$base_without/docs/pipeline-run/repo.md" "레포 기존"
expect "레포 기존 인데 system.md 가 없으면 실패하고 값과 경로를 댄다" \
  "$base_without/docs/pipeline-run/repo.md" 1 "레포 기존 인데 $base_without/docs/visual-system/system.md 가 없다" \
  --base "$base_without"
if grep -qF "신규" "$tmp/err"; then
  pass "파일 없음 위반이 값을 신규 로 바꾸라고 적는다"
else
  fail "파일 없음 위반에 신규 안내가 없다" "$(cat "$tmp/err")"
fi

ds_record "$base_with/docs/pipeline-run/repo.md" "레포 기존"
expect "레포 기존 이고 system.md 가 있으면 통과한다" \
  "$base_with/docs/pipeline-run/repo.md" 0 "" --base "$base_with"

ds_record "$base_without/docs/pipeline-run/claude.md" "claude.ai 기존"
expect "claude.ai 기존 인데 system.md 가 없으면 실패한다" \
  "$base_without/docs/pipeline-run/claude.md" 1 "claude.ai 기존 인데" --base "$base_without"

ds_record "$base_without/docs/pipeline-run/new.md" "신규"
expect "신규 는 system.md 가 없어도 통과한다" \
  "$base_without/docs/pipeline-run/new.md" 0 "" --base "$base_without"

expect "기존 값인데 --base 가 없으면 실패한다" \
  "$base_without/docs/pipeline-run/repo.md" 1 "--base 가 없다"

printf '%s\n' '# 파이프라인 런 인터뷰 기록 — 20990101-test' \
  '<!-- cc-run-interview v3; writer=autopilot; reader=design-discuss-unattended (driver dispatch); run-id=20990101-test;' \
  '     NOT a design doc; mechanism-local, never staged by a skill -->' \
  '' '## 시각 방향' '**브랜드**: 없음' '**디자인 시스템**: 레포 기존' > "$base_without/docs/pipeline-run/visual.md"
expect "시각 방향만 담은 기록도 레포 기존 인데 system.md 가 없으면 실패한다" \
  "$base_without/docs/pipeline-run/visual.md" 1 "가 없다" --base "$base_without"

# The reference check: the sub-block's form is tested with visual-config.sh; here
# only that its reasons stop the freeze, with and without an interview.
mkdir -p "$base_with/docs/visual"
printf 'one' > "$base_with/docs/visual/feature.ref-1.png"
ref_hash=$(sha256_of "$base_with/docs/visual/feature.ref-1.png")

# ref_section <reference value> [<sha256 of item 1>] — a `## 시각 방향` with that
# value and, when a hash is given, a `### 레퍼런스` block of one image.
ref_section() {
  printf '%s\n' '## 시각 방향' '**브랜드**: 없음' "**레퍼런스**: $1"
  [[ $# -ge 2 ]] || return 0
  printf '%s\n' '### 레퍼런스' '```' \
    "- 1 | 이미지 | docs/visual/feature.ref-1.png | sha256=$2 | https://example.invalid/a" \
    '  가져올 점: 카드 간격' '  제외할 점: 없음' '```'
}
ref_rec="$base_with/docs/pipeline-run/refs.md"

ref_section 'example.invalid' "$ref_hash" > "$ref_rec"
expect "레퍼런스 블록이 맞으면 통과한다" "$ref_rec" 0 "" --base "$base_with"
expect "레퍼런스 값이 있는데 --base 가 없으면 실패한다" "$ref_rec" 1 "--base 가 없다"
expect "레퍼런스 이미지가 --base 아래에 없으면 실패한다" "$ref_rec" 1 "항목 1: 이미지 파일이 없다" --base "$base_without"
expect "--base 디렉터리가 없으면 통과로 읽지 않는다" "$ref_rec" 1 "레퍼런스 검사를 끝내지 못했다" --base "$tmp/no-such-base"

ref_section 'example.invalid' "$(printf '%064d' 0)" > "$ref_rec"
expect "레퍼런스 이미지의 sha256 이 다르면 실패한다" "$ref_rec" 1 "항목 1: 이미지의 sha256" --base "$base_with"

ref_section 'example.invalid' > "$ref_rec"
expect "레퍼런스 값이 있는데 블록이 없으면 실패한다" "$ref_rec" 1 "하위 블록이 없다" --base "$base_with"

ref_section '없음' > "$ref_rec"
expect "레퍼런스가 없음이면 블록과 --base 없이 통과한다" "$ref_rec" 0 ""

{
  record "$ref_rec.full" "$KEYLINE
$GOOD_ITEMS"
  cat "$ref_rec.full"
  echo
  ref_section 'example.invalid'
} > "$ref_rec"
expect "인터뷰가 있는 기록도 레퍼런스 블록이 없으면 실패한다" "$ref_rec" 1 "하위 블록이 없다" --base "$base_with"

expect "--base 가 아닌 인자는 2 로 끝난다" "$tmp/ok.md" 2 "usage" --root "$base_with"

echo "test-interview-check: $passed passed, $failures failed"
if (( failures > 0 )); then
  exit 1
fi
exit 0
