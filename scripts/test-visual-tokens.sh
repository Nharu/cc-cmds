#!/usr/bin/env bash
# Executable specification of plugins/cc-cmds/orchestrator/visual-tokens.py.
#
# Cases (inline fixtures under a temporary directory):
#   cc-cmds shape   no theme wrapper: `size-` and `border-` tokens are dropped
#                   as a kind the canvas lacks; without a `### 글자 스타일`
#                   section each size token is a style with the line height of
#                   the same suffix and the first font family, and a weight or
#                   line height no style took is dropped; usage comes from
#                   tokens.md
#   themes          `@media (prefers-color-scheme: dark)` and
#                   `[data-theme="dark"]` wrappers both land in color.themes.Dark
#   references      a colour alias chain stays `{name}`, a non-colour `var()`
#                   is resolved, an alias under a non-colour name is still a
#                   colour, a missing reference and a cycle are dropped
#   colour drops    color-mix() and a CSS colour name are dropped, a non-colour
#                   value in a wrapper and a wrapper-only name are dropped
#   style section   the `### 글자 스타일` lines group the tokens; a line without
#                   a size token is dropped
#   determinism     two builds of the same input are byte-equal
#   verify          match (0); old shape, count mismatch, not JSON (1)
#   takeback        base, wrapper and alias edits, a resolved `var()`, a
#                   spelling-only difference, names added, two styles editing
#                   one token two ways, an unreadable file (1, nothing written),
#                   and every byte outside the edited values kept
#   fonts           `fonts.json` fills type.fonts, files and the fingerprint
#                   line that disagree are exit 2, `verify --fonts` checks font
#                   files and license texts, and takeback copies the font files
#                   and refuses a changed type.fonts and a changed first family
#   usage           unknown subcommand, missing option, missing file (2)
#
# Usage:
#   bash scripts/test-visual-tokens.sh
#
# Exit codes:
#   0 — every case passed
#   1 — at least one case failed
#   2 — the suite could not run (missing helper or python3)
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
TOOL="$repo_root/plugins/cc-cmds/orchestrator/visual-tokens.py"

[[ -f "$TOOL" ]] || { echo "test-visual-tokens: missing $TOOL" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "test-visual-tokens: python3 이 없다 — 이 시험은 건너뛰지 않는다" >&2; exit 2; }

passed=0
failures=0
pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-visual-tokens.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

vt() { python3 "$TOOL" "$@"; }

# check <name> <actual> <expected>
check() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 — got '$2' want '$3'"; fi
}

# has_line <name> <file> <exact line>
has_line() {
  if grep -qxF -- "$3" "$2"; then pass "$1"; else fail "$1 — no line '$3' in $(tr '\n' '|' < "$2")"; fi
}

# jget <json file> <python expression over o>
jget() {
  python3 -c 'import json,sys; o=json.load(open(sys.argv[1], encoding="utf-8")); print(eval(sys.argv[2]))' "$1" "$2"
}

TAB=$(printf '\t')

# --- cc-cmds shape ---
mkdir -p "$WORK/cc"
cat > "$WORK/cc/tokens.css" <<'EOF'
/* 라이트 단일 테마 */
:root {
  --color-page-bg: #f3f5f8;
  --color-brand: #11919f;
  --space-1: 2px;
  --space-4: 8px;
  --size-band: 48px;
  --border-1: 1px;
  --radius-1: 3px;
  --shadow-1: 0 1px 2px rgba(22, 32, 46, 0.06);
  --font-sans: -apple-system, "Apple SD Gothic Neo", sans-serif;
  --font-size-secondary: 12px;
  --font-size-body: 13px;
  --line-height-tight: 1.15;
  --line-height-body: 1.5;
  --font-weight-regular: 400;
  --font-weight-bold: 700;
  --font-numeric: tabular-nums;
}
EOF
cat > "$WORK/cc/tokens.md" <<'EOF'
# 토큰 쓰임

### 색

- `--color-page-bg` → `#f3f5f8` → 화면 바탕
- `--color-brand` → `#11919f` → 강조

### 간격

- `--space-1` → `2px` → 미세 간격
EOF
vt build "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" > "$WORK/cc/out.json"
vt report "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" > "$WORK/cc/report.txt"
has_line "cc-cmds: size- 는 캔버스에 없는 종류로 빠진다" "$WORK/cc/report.txt" "빠짐${TAB}size-band${TAB}캔버스에 그 종류가 없음"
has_line "cc-cmds: border- 는 캔버스에 없는 종류로 빠진다" "$WORK/cc/report.txt" "빠짐${TAB}border-1${TAB}캔버스에 그 종류가 없음"
has_line "cc-cmds: 글꼴 목록이 아닌 font- 는 빠진다" "$WORK/cc/report.txt" "빠짐${TAB}font-numeric${TAB}캔버스에 그 종류가 없음"
has_line "cc-cmds: 접미사가 맞지 않는 굵기는 빠진다" "$WORK/cc/report.txt" "빠짐${TAB}font-weight-bold${TAB}글자 스타일 묶음에 들지 않음"
has_line "cc-cmds: 어느 스타일에도 들지 않은 줄간격은 빠진다" "$WORK/cc/report.txt" "빠짐${TAB}line-height-tight${TAB}글자 스타일 묶음에 들지 않음"
has_line "cc-cmds: 색 수" "$WORK/cc/report.txt" "수${TAB}color.tokens${TAB}2"
has_line "cc-cmds: 스타일 수" "$WORK/cc/report.txt" "수${TAB}type.groups.styles${TAB}2"
check "cc-cmds: body 스타일은 같은 접미사 줄간격과 첫 글꼴 집합을 붙인다" \
  "$(jget "$WORK/cc/out.json" 'o["type"]["groups"][0]["styles"][1]')" \
  "{'name': 'body', 'fontFamily': '{font-sans}', 'fontSize': '13px', 'lineHeight': '1.5'}"
check "cc-cmds: 그룹 이름은 기본이다" "$(jget "$WORK/cc/out.json" 'o["type"]["groups"][0]["name"]')" "기본"
check "cc-cmds: 쓰임은 tokens.md 에서 온다" "$(jget "$WORK/cc/out.json" 'o["color"]["tokens"][0]["usage"]')" "화면 바탕"
check "cc-cmds: tokens.md 줄이 없으면 쓰임은 빈 문자열이다" "$(jget "$WORK/cc/out.json" 'repr(o["spacing"]["tokens"][1]["usage"])')" "''"
check "cc-cmds: 글꼴 집합 값은 바이트 그대로다" "$(jget "$WORK/cc/out.json" 'o["type"]["families"][0]["value"]')" '-apple-system, "Apple SD Gothic Neo", sans-serif'
check "cc-cmds: 비어 있는 테마도 키를 쓴다" "$(jget "$WORK/cc/out.json" 'o["color"]["themes"]')" "{}"
check "cc-cmds: type.fonts 는 빈 목록이다" "$(jget "$WORK/cc/out.json" 'o["type"]["fonts"]')" "[]"
check "cc-cmds: 그림자와 모서리" "$(jget "$WORK/cc/out.json" '(o["shadow"]["tokens"][0]["name"], o["radius"]["tokens"][0]["value"])')" "('shadow-1', '3px')"

# --- themes ---
mkdir -p "$WORK/th"
cat > "$WORK/th/media.css" <<'EOF'
:root {
  --color-page-bg: #ffffff;
  --color-text: #111111;
}
@media (prefers-color-scheme: dark) {
  :root {
    --color-page-bg: #111418;
  }
}
EOF
cat > "$WORK/th/attr.css" <<'EOF'
:root {
  --color-page-bg: #ffffff;
  --color-text: #111111;
}
:root[data-theme="dark"] {
  --color-page-bg: #111418;
}
EOF
: > "$WORK/th/tokens.md"
vt build "$WORK/th/media.css" "$WORK/th/tokens.md" > "$WORK/th/media.json"
vt build "$WORK/th/attr.css" "$WORK/th/tokens.md" > "$WORK/th/attr.json"
check "themes: @media 래퍼는 color.themes.Dark 에 실린다" "$(jget "$WORK/th/media.json" 'o["color"]["themes"]')" "{'Dark': {'color-page-bg': '#111418'}}"
check "themes: data-theme 래퍼도 color.themes.Dark 에 실린다" "$(jget "$WORK/th/attr.json" 'o["color"]["themes"]')" "{'Dark': {'color-page-bg': '#111418'}}"
check "themes: 기본 값은 color.tokens 에 남는다" "$(jget "$WORK/th/media.json" 'o["color"]["tokens"][0]["value"]')" "#ffffff"

# --- references ---
mkdir -p "$WORK/ref"
cat > "$WORK/ref/tokens.css" <<'EOF'
:root {
  --color-brand: #11919f;
  --color-focus: var(--color-brand);
  --color-ring: var(--color-focus);
  --focus-outline: var(--color-brand);
  --space-b: 8px;
  --space-a: var(--space-b);
  --gap-x: var(--missing);
  --radius-a: var(--radius-b);
  --radius-b: var(--radius-a);
}
EOF
: > "$WORK/ref/tokens.md"
vt build "$WORK/ref/tokens.css" "$WORK/ref/tokens.md" > "$WORK/ref/out.json"
vt report "$WORK/ref/tokens.css" "$WORK/ref/tokens.md" > "$WORK/ref/report.txt"
check "references: 별칭 사슬은 가리키는 이름으로 쓴다" \
  "$(jget "$WORK/ref/out.json" '[t["value"] for t in o["color"]["tokens"]]')" \
  "['#11919f', '{color-brand}', '{color-focus}', '{color-brand}']"
check "references: 색 아닌 var() 는 푼다" "$(jget "$WORK/ref/out.json" '[t["value"] for t in o["spacing"]["tokens"]]')" "['8px', '8px']"
has_line "references: 없는 이름의 참조는 빠진다" "$WORK/ref/report.txt" "빠짐${TAB}gap-x${TAB}풀 수 없는 참조"
has_line "references: 순환 참조는 빠진다" "$WORK/ref/report.txt" "빠짐${TAB}radius-a${TAB}풀 수 없는 참조"

# --- colour drops ---
mkdir -p "$WORK/cd"
cat > "$WORK/cd/tokens.css" <<'EOF'
:root {
  --color-brand: #11919f;
  --color-mixed: color-mix(in srgb, var(--color-brand) 50%, white);
  --color-clear: transparent;
  --shadow-1: 0 1px 2px rgba(0, 0, 0, 0.1);
}
@media (prefers-color-scheme: dark) {
  :root {
    --shadow-1: 0 1px 2px rgba(0, 0, 0, 0.5);
    --color-only-dark: #000000;
  }
}
.card {
  --color-card: #ffffff;
}
EOF
: > "$WORK/cd/tokens.md"
vt report "$WORK/cd/tokens.css" "$WORK/cd/tokens.md" > "$WORK/cd/report.txt"
has_line "colour drops: color-mix() 는 빠진다" "$WORK/cd/report.txt" "빠짐${TAB}color-mixed${TAB}캔버스가 읽지 못하는 색 값"
has_line "colour drops: CSS 이름 색은 빠진다" "$WORK/cd/report.txt" "빠짐${TAB}color-clear${TAB}캔버스가 읽지 못하는 색 값"
has_line "colour drops: 래퍼 안 색 아닌 값은 빠진다" "$WORK/cd/report.txt" "빠짐${TAB}shadow-1${TAB}테마별 값은 색만 실음"
has_line "colour drops: 래퍼에만 있는 이름은 빠진다" "$WORK/cd/report.txt" "빠짐${TAB}color-only-dark${TAB}기본 테마 선언 없음"
has_line "colour drops: 알 수 없는 선택자는 빠진다" "$WORK/cd/report.txt" "빠짐${TAB}color-card${TAB}알 수 없는 선택자"
has_line "colour drops: 기본 그림자 값은 실린다" "$WORK/cd/report.txt" "수${TAB}shadow.tokens${TAB}1"

# --- style section ---
mkdir -p "$WORK/ss"
cat > "$WORK/ss/tokens.css" <<'EOF'
:root {
  --font-sans: system-ui, sans-serif;
  --font-size-body: 13px;
  --font-size-title: 20px;
  --line-height-tight: 1.15;
  --line-height-body: 1.5;
  --font-weight-regular: 400;
  --font-weight-bold: 700;
  --font-weight-black: 900;
}
EOF
cat > "$WORK/ss/tokens.md" <<'EOF'
# 토큰 쓰임

### 글꼴

- `--font-sans` → `system-ui, sans-serif` → 모든 글자

### 글자 스타일

- `body` → `--font-size-body` / `--line-height-body` / `--font-weight-regular` / `--font-sans`
- `title` → `--font-size-title` / `--line-height-tight` / `--font-weight-bold`
- `broken` → `--line-height-body` / `--font-weight-bold`
EOF
vt build "$WORK/ss/tokens.css" "$WORK/ss/tokens.md" > "$WORK/ss/out.json"
vt report "$WORK/ss/tokens.css" "$WORK/ss/tokens.md" > "$WORK/ss/report.txt"
check "style section: 절의 줄이 스타일이다" \
  "$(jget "$WORK/ss/out.json" 'o["type"]["groups"][0]["styles"]')" \
  "[{'name': 'body', 'fontFamily': '{font-sans}', 'fontSize': '13px', 'lineHeight': '1.5', 'fontWeight': '400'}, {'name': 'title', 'fontSize': '20px', 'lineHeight': '1.15', 'fontWeight': '700'}]"
has_line "style section: 크기 토큰 없는 줄은 빠진다" "$WORK/ss/report.txt" "빠짐${TAB}broken${TAB}글자 스타일 줄 오류"
has_line "style section: 어느 줄에도 없는 굵기는 빠진다" "$WORK/ss/report.txt" "빠짐${TAB}font-weight-black${TAB}글자 스타일 묶음에 들지 않음"

# --- determinism ---
vt build "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" > "$WORK/cc/out2.json"
if cmp -s "$WORK/cc/out.json" "$WORK/cc/out2.json"; then pass "determinism: 같은 입력의 build 두 번은 바이트가 같다"; else fail "determinism: 같은 입력의 build 두 번은 바이트가 같다"; fi
check "determinism: 끝 줄바꿈은 하나다" "$(tail -c 2 "$WORK/cc/out.json" | od -An -c | tr -d ' ')" '}\n'

# --- verify ---
rc=0; vt verify "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" --json "$WORK/cc/out.json" > "$WORK/cc/v1.txt" || rc=$?
check "verify: 같은 바이트는 일치(0)" "$rc" "0"
has_line "verify: 일치 판정 줄" "$WORK/cc/v1.txt" "판정${TAB}일치"
has_line "verify: report 줄도 낸다" "$WORK/cc/v1.txt" "빠짐${TAB}size-band${TAB}캔버스에 그 종류가 없음"
printf '{"tokens":[{"name":"color-brand","value":"#11919f","usage":""}]}\n' > "$WORK/cc/old.json"
rc=0; vt verify "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" --json "$WORK/cc/old.json" > "$WORK/cc/v2.txt" || rc=$?
check "verify: 옛 꼴은 불일치(1)" "$rc" "1"
has_line "verify: 옛 꼴 판정 줄" "$WORK/cc/v2.txt" "판정${TAB}불일치${TAB}옛 꼴"
python3 -c 'import json,sys; o=json.load(open(sys.argv[1])); o["color"]["tokens"].pop(); open(sys.argv[2],"w").write(json.dumps(o))' "$WORK/cc/out.json" "$WORK/cc/short.json"
rc=0; vt verify "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" --json "$WORK/cc/short.json" > "$WORK/cc/v3.txt" || rc=$?
check "verify: 수가 다르면 불일치(1)" "$rc" "1"
has_line "verify: 수 불일치는 종류와 두 수를 적는다" "$WORK/cc/v3.txt" "판정${TAB}불일치${TAB}수 다름 — color.tokens 로컬 2 되읽음 1"
printf 'not json' > "$WORK/cc/bad.json"
rc=0; vt verify "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" --json "$WORK/cc/bad.json" > "$WORK/cc/v4.txt" || rc=$?
check "verify: JSON 아님은 불일치(1)" "$rc" "1"
has_line "verify: JSON 아님 판정 줄" "$WORK/cc/v4.txt" "판정${TAB}불일치${TAB}JSON 아님"

# --- takeback ---
mkdir -p "$WORK/tb"
cat > "$WORK/tb/tokens.css" <<'EOF'
/* 토큰 */
:root {
  --color-page-bg: #ffffff;
  --color-brand: #11919f;
  --color-focus: var(--color-brand);
  --space-b: 8px;
  --space-a: var(--space-b);
  --font-size-body: 13px;
  --font-size-caption: 11px;
  --line-height-body: 1.5;
}
@media (prefers-color-scheme: dark) {
  :root {
    --color-page-bg: #111418; /* 어두운 바탕 */
  }
}
EOF
cat > "$WORK/tb/tokens.md" <<'EOF'
# 토큰 쓰임

### 색

- `--color-page-bg` → `#ffffff` → 화면 바탕
- `--color-brand` → `#11919f` → 강조

### 글자 스타일

- `body` → `--font-size-body` / `--line-height-body`
- `caption` → `--font-size-caption` / `--line-height-body`
EOF
vt build "$WORK/tb/tokens.css" "$WORK/tb/tokens.md" > "$WORK/tb/base.json"
# edit <out json> <python statements over o>
edit() {
  python3 -c 'import json,sys; o=json.load(open(sys.argv[1], encoding="utf-8")); exec(sys.argv[3]); open(sys.argv[2],"w",encoding="utf-8").write(json.dumps(o, ensure_ascii=False))' \
    "$WORK/tb/base.json" "$1" "$2"
}

# no edit, only spelling differences
edit "$WORK/tb/same.json" 'o["color"]["tokens"][1]["value"]="#11919F"; o["spacing"]["tokens"][0]["value"]="  8px "'
rc=0; vt takeback "$WORK/tb/tokens.css" "$WORK/tb/tokens.md" --json "$WORK/tb/same.json" --out "$WORK/tb/o0" > "$WORK/tb/s0.txt" || rc=$?
check "takeback: 표기만 다른 값은 편집이 아니다(0)" "$rc" "0"
check "takeback: 변경 없음" "$(cat "$WORK/tb/s0.txt")" "변경 없음"
if cmp -s "$WORK/tb/tokens.css" "$WORK/tb/o0/tokens.css" && cmp -s "$WORK/tb/tokens.md" "$WORK/tb/o0/tokens.md"; then
  pass "takeback: 변경 없으면 후보는 바이트 그대로다"
else
  fail "takeback: 변경 없으면 후보는 바이트 그대로다"
fi

# base, wrapper, alias and resolved var() edits
edit "$WORK/tb/e1.json" '
o["color"]["tokens"][1]["value"]="#ABCDEF"
o["color"]["tokens"][2]["value"]="{color-page-bg}"
o["color"]["themes"]["Dark"]["color-page-bg"]="#000000"
o["spacing"]["tokens"][1]["value"]="9px"
'
rc=0; vt takeback "$WORK/tb/tokens.css" "$WORK/tb/tokens.md" --json "$WORK/tb/e1.json" --out "$WORK/tb/o1" > "$WORK/tb/s1.txt" || rc=$?
check "takeback: 편집 회수(0)" "$rc" "0"
has_line "takeback: 기본 값 편집" "$WORK/tb/s1.txt" "바뀜${TAB}color-brand${TAB}Light${TAB}#11919f${TAB}#ABCDEF"
has_line "takeback: 별칭 편집" "$WORK/tb/s1.txt" "바뀜${TAB}color-focus${TAB}Light${TAB}{color-brand}${TAB}{color-page-bg}"
has_line "takeback: 래퍼 안 값 편집" "$WORK/tb/s1.txt" "바뀜${TAB}color-page-bg${TAB}Dark${TAB}#111418${TAB}#000000"
has_line "takeback: var() 였던 간격은 별칭 풀림" "$WORK/tb/s1.txt" "바뀜${TAB}space-a${TAB}Light${TAB}8px${TAB}9px${TAB}별칭 풀림"
python3 - "$WORK/tb/tokens.css" "$WORK/tb/expected.css" <<'PY'
import sys
s = open(sys.argv[1], encoding="utf-8").read()
for a, b in (("--color-brand: #11919f;", "--color-brand: #ABCDEF;"),
             ("--color-focus: var(--color-brand);", "--color-focus: var(--color-page-bg);"),
             ("--space-a: var(--space-b);", "--space-a: 9px;"),
             ("--color-page-bg: #111418; /*", "--color-page-bg: #000000; /*")):
    assert s.count(a) == 1, a
    s = s.replace(a, b)
open(sys.argv[2], "w", encoding="utf-8").write(s)
PY
if cmp -s "$WORK/tb/expected.css" "$WORK/tb/o1/tokens.css"; then
  pass "takeback: 편집한 값 밖의 바이트는 그대로다"
else
  fail "takeback: 편집한 값 밖의 바이트는 그대로다 — $(diff "$WORK/tb/expected.css" "$WORK/tb/o1/tokens.css" | tr '\n' '|')"
fi
has_line "takeback: tokens.md 는 값 칸만 바뀐다" "$WORK/tb/o1/tokens.md" '- `--color-brand` → `#ABCDEF` → 강조'

# names added and removed, and two styles editing one token two ways
edit "$WORK/tb/e2.json" '
o["color"]["tokens"].append({"name":"color-new","value":"#123456","usage":""})
o["spacing"]["tokens"].pop()
st = o["type"]["groups"][0]["styles"]
st[0]["lineHeight"]="1.4"; st[1]["lineHeight"]="1.6"
'
rc=0; vt takeback "$WORK/tb/tokens.css" "$WORK/tb/tokens.md" --json "$WORK/tb/e2.json" --out "$WORK/tb/o2" > "$WORK/tb/s2.txt" || rc=$?
check "takeback: 받지 않는 편집도 종료 0" "$rc" "0"
has_line "takeback: 늘어난 이름은 받지 않는다" "$WORK/tb/s2.txt" "안받음${TAB}color-new${TAB}이름이 늘거나 줆"
has_line "takeback: 사라진 이름은 받지 않는다" "$WORK/tb/s2.txt" "안받음${TAB}space-a${TAB}이름이 늘거나 줆"
has_line "takeback: 스타일 공유 토큰 충돌은 받지 않는다" "$WORK/tb/s2.txt" "안받음${TAB}line-height-body${TAB}스타일 공유 토큰 충돌"
if cmp -s "$WORK/tb/tokens.css" "$WORK/tb/o2/tokens.css"; then pass "takeback: 받지 않은 편집은 후보를 바꾸지 않는다"; else fail "takeback: 받지 않은 편집은 후보를 바꾸지 않는다"; fi

# one style edits a shared token, the other leaves it
edit "$WORK/tb/e3.json" 'o["type"]["groups"][0]["styles"][0]["lineHeight"]="1.4"'
vt takeback "$WORK/tb/tokens.css" "$WORK/tb/tokens.md" --json "$WORK/tb/e3.json" --out "$WORK/tb/o3" > "$WORK/tb/s3.txt"
has_line "takeback: 스타일 필드는 원래 토큰으로 돌아간다" "$WORK/tb/s3.txt" "바뀜${TAB}line-height-body${TAB}Light${TAB}1.5${TAB}1.4"
if grep -qF -- '--line-height-body: 1.4;' "$WORK/tb/o3/tokens.css"; then pass "takeback: 스타일 편집이 후보 tokens.css 에 쓰인다"; else fail "takeback: 스타일 편집이 후보 tokens.css 에 쓰인다"; fi

# unreadable canvas file
rc=0; vt takeback "$WORK/tb/tokens.css" "$WORK/tb/tokens.md" --json "$WORK/cc/old.json" --out "$WORK/tb/o4" > "$WORK/tb/s4.txt" || rc=$?
check "takeback: 옛 꼴은 판독 실패(1)" "$rc" "1"
check "takeback: 판독 실패 줄" "$(cat "$WORK/tb/s4.txt")" "회수 판독 실패"
if [[ -e "$WORK/tb/o4" ]]; then fail "takeback: 판독 실패는 아무것도 쓰지 않는다"; else pass "takeback: 판독 실패는 아무것도 쓰지 않는다"; fi

# --- fonts ---
mkdir -p "$WORK/fo/fonts"
FONTS="$repo_root/plugins/cc-cmds/orchestrator/visual-fonts.py"
printf 'wOF2 one' > "$WORK/fo/fonts/gowun-batang-400.woff2"
printf 'wOF2 two' > "$WORK/fo/fonts/gowun-batang-700-italic.woff2"
printf 'OFL text\n' > "$WORK/fo/fonts/gowun-batang-LICENSE.txt"
cat > "$WORK/fo/fonts.md" <<'EOF'
- Gowun Batang | 세리프 | 400 | 보통 | google | 저자 선택: 제목
- Gowun Batang | 세리프 | 700 | 기울임 | google | 저자 선택: 강조
EOF
python3 - "$WORK/fo" <<'PY'
import hashlib, json, os, sys
d = sys.argv[1]
sha = lambda n: hashlib.sha256(open(os.path.join(d, n), "rb").read()).hexdigest()
lic = "fonts/gowun-batang-LICENSE.txt"
fonts, choices = [], []
for w, s, n in (("400", "normal", "fonts/gowun-batang-400.woff2"),
                ("700", "italic", "fonts/gowun-batang-700-italic.woff2")):
    fonts.append({"family": "Gowun Batang", "weight": w, "style": s, "file": n, "sha256": sha(n),
                  "source": "google", "license": "OFL", "licenseFile": lic, "licenseSha256": sha(lic)})
    choices.append({"family": "Gowun Batang", "kind": "세리프", "weight": w, "style": s, "source": "google"})
json.dump({"version": 1, "choices": choices, "fonts": fonts, "missing": []},
          open(os.path.join(d, "fonts.json"), "w", encoding="utf-8"), ensure_ascii=False)
PY
cat > "$WORK/fo/tokens.css" <<'EOF'
:root {
  --font-serif: "Gowun Batang", serif;
  --font-size-body: 13px;
}
EOF
: > "$WORK/fo/tokens.md"
python3 "$FONTS" css "$WORK/fo" > "$WORK/fo.body"
fo_sha=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$WORK/fo.body")
cp "$WORK/fo/tokens.css" "$WORK/fo.nomark.css"
printf '/* cc-fonts sha256=%s */\n' "$fo_sha" >> "$WORK/fo/tokens.css"
rc=0; vt build "$WORK/fo/tokens.css" "$WORK/fo/tokens.md" > "$WORK/fo.json" || rc=$?
check "fonts: 지문이 맞는 build 는 0" "$rc" "0"
check "fonts: type.fonts 는 실은 파일의 목록이고 기울임만 style 을 적는다" "$(jget "$WORK/fo.json" 'o["type"]["fonts"]')" \
  "[{'family': 'Gowun Batang', 'file': 'fonts/gowun-batang-400.woff2', 'weight': '400'}, {'family': 'Gowun Batang', 'file': 'fonts/gowun-batang-700-italic.woff2', 'weight': '700', 'style': 'italic'}]"
check "fonts: 플러그인 트리에 __pycache__ 를 남기지 않는다" \
  "$(find "$repo_root/plugins/cc-cmds/orchestrator" -name 'visual*fonts*.pyc' | wc -l | tr -d ' ')" "0"

# fo_copy <dir> — a fresh copy of the font fixture
fo_copy() { rm -rf "$1"; cp -R "$WORK/fo" "$1"; }
fo_copy "$WORK/fo1"; cp "$WORK/fo.nomark.css" "$WORK/fo1/tokens.css"
rc=0; vt build "$WORK/fo1/tokens.css" "$WORK/fo1/tokens.md" >/dev/null 2>&1 || rc=$?
check "fonts: 글꼴을 실었는데 지문 줄이 없으면 2" "$rc" "2"
fo_copy "$WORK/fo1"; printf 'x' >> "$WORK/fo1/fonts/gowun-batang-400.woff2"
for sub in build report; do
  rc=0; vt "$sub" "$WORK/fo1/tokens.css" "$WORK/fo1/tokens.md" >/dev/null 2>&1 || rc=$?
  check "fonts: 글꼴 파일이 기록과 다르면 $sub 는 2" "$rc" "2"
done
fo_copy "$WORK/fo1"; rm "$WORK/fo1/fonts.json"
rc=0; vt build "$WORK/fo1/tokens.css" "$WORK/fo1/tokens.md" >/dev/null 2>&1 || rc=$?
check "fonts: 지문 줄만 있고 fonts.json 이 없으면 2" "$rc" "2"

# fo_verify <name> <want rc> <want line> [--fonts DIR]
fo_verify() {
  local name=$1 want=$2 line=$3 rc=0
  shift 3
  vt verify "$WORK/fo/tokens.css" "$WORK/fo/tokens.md" --json "$WORK/fo.json" "$@" > "$WORK/fo.v" || rc=$?
  check "$name — 종료" "$rc" "$want"
  has_line "$name" "$WORK/fo.v" "판정${TAB}$line"
}
fo_verify "fonts: verify 는 같은 파일이면 일치" 0 "일치" --fonts "$WORK/fo/fonts"
fo_verify "fonts: --fonts 없는 verify 는 불일치" 1 "불일치${TAB}실은 글꼴이 있는데 --fonts 가 없음"
for n in gowun-batang-400.woff2 gowun-batang-LICENSE.txt; do
  rm -rf "$WORK/back"; cp -R "$WORK/fo/fonts" "$WORK/back"
  printf 'x' >> "$WORK/back/$n"
  fo_verify "fonts: 되읽은 $n 이 다르면 불일치" 1 "불일치${TAB}글꼴 파일 다름 — fonts/$n" --fonts "$WORK/back"
  rm "$WORK/back/$n"
  fo_verify "fonts: 되읽은 $n 이 없으면 불일치" 1 "불일치${TAB}글꼴 파일 없음 — fonts/$n" --fonts "$WORK/back"
done

# fo_take <out dir> <python statements over o>
fo_take() {
  python3 -c 'import json,sys; o=json.load(open(sys.argv[1], encoding="utf-8")); exec(sys.argv[3]); open(sys.argv[2],"w",encoding="utf-8").write(json.dumps(o, ensure_ascii=False))' \
    "$WORK/fo.json" "$WORK/fo.edit.json" "$2"
  vt takeback "$WORK/fo/tokens.css" "$WORK/fo/tokens.md" --json "$WORK/fo.edit.json" --out "$1" > "$WORK/fo.t"
}
fo_take "$WORK/fot1" 'o["type"]["families"][0]["value"]="\"gowun batang\", Georgia, serif"'
has_line "fonts: 맨 앞 계열이 그대로인 편집은 받는다" "$WORK/fo.t" "바뀜${TAB}font-serif${TAB}Light${TAB}\"Gowun Batang\", serif${TAB}\"gowun batang\", Georgia, serif"
if diff -r "$WORK/fo/fonts" "$WORK/fot1/fonts" >/dev/null && cmp -s "$WORK/fo/fonts.json" "$WORK/fot1/fonts.json" \
    && cmp -s "$WORK/fo/fonts.md" "$WORK/fot1/fonts.md"; then
  pass "fonts: takeback 은 글꼴 파일을 함께 복사한다"
else
  fail "fonts: takeback 은 글꼴 파일을 함께 복사한다"
fi
rc=0; vt build "$WORK/fot1/tokens.css" "$WORK/fot1/tokens.md" > "$WORK/fot1.json" || rc=$?
check "fonts: 후보 디렉터리의 build 는 0" "$rc" "0"
fo_take "$WORK/fot2" 'o["type"]["families"][0]["value"]="Georgia, \"Gowun Batang\", serif"; o["type"]["fonts"].pop()'
check "fonts: 바뀐 맨 앞 계열과 바뀐 type.fonts 는 받지 않는다" "$(cat "$WORK/fo.t")" \
  "안받음${TAB}font-serif${TAB}맨 앞 글꼴을 바꾸려면 수정 요청 으로 적어야 함
안받음${TAB}type.fonts${TAB}글꼴 파일 목록은 캔버스에서 받지 않음"
if cmp -s "$WORK/fo/tokens.css" "$WORK/fot2/tokens.css"; then pass "fonts: 받지 않은 편집은 후보를 바꾸지 않는다"; else fail "fonts: 받지 않은 편집은 후보를 바꾸지 않는다"; fi
# a second chosen family, carried or not, may be put first
fo_copy "$WORK/fo2"
python3 - "$WORK/fo2/fonts.json" <<'PY'
import json, sys
o = json.load(open(sys.argv[1], encoding="utf-8"))
o["choices"].append({"family": "Nanum Myeongjo", "kind": "세리프", "weight": "400", "style": "normal", "source": "google"})
json.dump(o, open(sys.argv[1], "w", encoding="utf-8"), ensure_ascii=False)
PY
python3 -c 'import json,sys; o=json.load(open(sys.argv[1], encoding="utf-8")); o["type"]["families"][0]["value"]="\"nanum  myeongjo\", \"Gowun Batang\", serif"; json.dump(o, open(sys.argv[2],"w",encoding="utf-8"), ensure_ascii=False)' "$WORK/fo.json" "$WORK/fo2.edit.json"
vt takeback "$WORK/fo2/tokens.css" "$WORK/fo2/tokens.md" --json "$WORK/fo2.edit.json" --out "$WORK/fot3" > "$WORK/fo.t"
check "fonts: 고른 다른 계열을 맨 앞에 둔 편집은 받는다" "$(cat "$WORK/fo.t")" \
  "바뀜${TAB}font-serif${TAB}Light${TAB}\"Gowun Batang\", serif${TAB}\"nanum  myeongjo\", \"Gowun Batang\", serif"
if grep -qF -- '--font-serif: "nanum  myeongjo", "Gowun Batang", serif;' "$WORK/fot3/tokens.css"; then pass "fonts: 받은 맨 앞 계열이 후보 tokens.css 에 쓰인다"; else fail "fonts: 받은 맨 앞 계열이 후보 tokens.css 에 쓰인다"; fi
rc=0; vt build "$WORK/fot3/tokens.css" "$WORK/fot3/tokens.md" >/dev/null || rc=$?
check "fonts: 맨 앞 계열을 받은 후보의 build 는 0" "$rc" "0"
vt build "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" > "$WORK/cc.base.json"
python3 -c 'import json,sys; o=json.load(open(sys.argv[1], encoding="utf-8")); o["type"]["families"][0]["value"]="Georgia, serif"; json.dump(o, open(sys.argv[2],"w",encoding="utf-8"), ensure_ascii=False)' "$WORK/cc.base.json" "$WORK/cc.edit.json"
vt takeback "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" --json "$WORK/cc.edit.json" --out "$WORK/cco" > "$WORK/cc.t"
has_line "fonts: fonts.json 이 없으면 맨 앞 계열 편집도 받는다" "$WORK/cc.t" "바뀜${TAB}font-sans${TAB}Light${TAB}-apple-system, \"Apple SD Gothic Neo\", sans-serif${TAB}Georgia, serif"

# --- usage ---
rc=0; vt frob "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" >/dev/null 2>&1 || rc=$?
check "usage: 모르는 하위 명령은 2" "$rc" "2"
rc=0; vt verify "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" >/dev/null 2>&1 || rc=$?
check "usage: --json 없는 verify 는 2" "$rc" "2"
rc=0; vt takeback "$WORK/cc/tokens.css" "$WORK/cc/tokens.md" --json "$WORK/cc/out.json" >/dev/null 2>&1 || rc=$?
check "usage: --out 없는 takeback 은 2" "$rc" "2"
rc=0; vt build "$WORK/none.css" "$WORK/cc/tokens.md" >/dev/null 2>&1 || rc=$?
check "usage: 없는 입력 파일은 2" "$rc" "2"

echo "test-visual-tokens: $passed passed, $failures failed"
[[ "$failures" -eq 0 ]]
