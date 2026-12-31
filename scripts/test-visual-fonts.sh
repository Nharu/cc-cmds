#!/usr/bin/env bash
# Executable specification of plugins/cc-cmds/orchestrator/visual-fonts.py.
#
# Every run of the helper gets a PATH that holds nothing but this suite's
# fakes — `curl`, `pyftsubset` and a `python3` that starts the real
# interpreter — and a PYTHONPATH whose first entry is a fake `fontTools`
# package. So no case reaches the network, and a tool installed on the host is
# never what answers.
#
#   fake curl        looks the URL up in a route table (`<url> TAB <answer> TAB
#                    <body file>`, answer an HTTP code or `exit<n>`), answers
#                    404 for any other URL, fails with 63 when the body is
#                    larger than `--max-filesize`, and logs its arguments
#   fake pyftsubset  and `python3 -m fontTools.subset`: FAKE_TOOL1 / FAKE_TOOL2
#                    are `ok`, `broken` (every call fails) or `nobrotli`
#                    (`--help` works, `--flavor=woff2` fails)
#
# Cases (inline fixtures under a temporary directory):
#   google       URLs, curl arguments, the record, the license text, one
#                fingerprint line equal to the sha256 of `css`, italic, and the
#                characters the tool is given
#   pretendard   the shipped subset, not subset again; no italic
#   failures     404, timeout, size, a css2 answer with another host or two
#                URLs, no license text, a source that is not allowed, a path or
#                a symbolic link out of the repository, no --repo, a fifth font,
#                a malformed line, a line that is no list line, a line with no
#                reason — each exit 0 with its reason; blank lines, headings and
#                code fences are not recorded
#   tools        none, broken, no brotli, only the second one working
#   repo         sibling and parent license files, the name table of a ttf and a
#                woff, a woff2 with no sibling, a broken name table
#   reserved     a reserved font name is recorded and reported; the license
#                body's definition of the term is not one
#   from         a prior directory survives a dead network, the same directory
#                rewrites the fingerprint line, a changed file is fetched again
#   fingerprint  tokens.css stays byte for byte with no font; an author's line
#                is replaced; unused files are removed
#   place        the three places, replacing, removing, twice the same bytes
#   original     the unsubset files, and none for a font that failed, for a
#                repository font changed after the record, or when the record,
#                the font files and the fingerprint line do not agree
#   usage        missing inputs, wrong arguments and a broken fonts.json (2)
#
# Usage:
#   bash scripts/test-visual-fonts.sh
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
TOOL="$repo_root/plugins/cc-cmds/orchestrator/visual-fonts.py"

[[ -f "$TOOL" ]] || { echo "test-visual-fonts: missing $TOOL" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "test-visual-fonts: python3 이 없다 — 이 시험은 건너뛰지 않는다" >&2; exit 2; }
PY=$(python3 -c 'import sys; print(sys.executable)')

passed=0
failures=0
pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/test-visual-fonts.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd -P "$T" && pwd -P)
TAB=$(printf '\t')
export PYTHONDONTWRITEBYTECODE=1

# check <name> <actual> <expected>
check() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 — got '$2' want '$3'"; fi
}

# has_line <name> <file> <exact line>
has_line() {
  if grep -qxF -- "$3" "$2"; then pass "$1"; else fail "$1 — no line '$3' in $(tr '\n' '|' < "$2")"; fi
}

# same <name> <file> <file>
same() {
  if cmp -s "$2" "$3"; then pass "$1"; else fail "$1 — 바이트가 다르다"; fi
}

# jget <directory> <python expression over o> — read its fonts.json
jget() {
  "$PY" -c 'import json,sys; o=json.load(open(sys.argv[1], encoding="utf-8")); print(eval(sys.argv[2]))' "$1/fonts.json" "$2"
}

sha_of() {
  "$PY" -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"
}

# --- fakes --------------------------------------------------------------------
mkdir -p "$T/bin" "$T/bin-notool" "$T/pylib/fontTools" "$T/body"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$PY" > "$T/bin/python3"
printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$PY" "$T/fake-curl.py" > "$T/bin/curl"
printf '#!/bin/sh\nFAKE_TOOL2=$FAKE_TOOL1 exec "%s" "%s" "$@"\n' "$PY" "$T/pylib/fontTools/subset.py" > "$T/bin/pyftsubset"
chmod +x "$T/bin/python3" "$T/bin/curl" "$T/bin/pyftsubset"
cp "$T/bin/python3" "$T/bin/curl" "$T/bin-notool/"
cat > "$T/fake-curl.py" <<'PY'
import os, sys
args = sys.argv[1:]
with open(os.environ["FAKE_LOG"], "a") as f:
    f.write(" ".join(args) + "\n")
url, out, limit = args[-1], args[args.index("-o") + 1], int(args[args.index("--max-filesize") + 1])
answer, body = "404", None
for line in open(os.environ["FAKE_ROUTES"], encoding="utf-8"):
    u, a, b = line.rstrip("\n").split("\t")
    if u == url:
        answer, body = a, b
if answer.startswith("exit"):
    sys.exit(int(answer[4:]))
data = open(body, "rb").read() if body else b"not found"
if len(data) > limit:
    sys.exit(63)
open(out, "wb").write(data)
sys.stdout.write(answer)
PY
: > "$T/pylib/fontTools/__init__.py"
cat > "$T/pylib/fontTools/subset.py" <<'PY'
import hashlib, os, sys
mode = os.environ["FAKE_TOOL2"]
args = sys.argv[1:]
if "--help" in args and mode != "broken":
    sys.exit(0)
opt = dict(a[2:].split("=", 1) for a in args if a.startswith("--") and "=" in a)
if mode == "broken":
    sys.exit("bad interpreter: no such file")
if mode == "nobrotli" and opt.get("flavor") == "woff2":
    sys.exit("Traceback (most recent call last):\nModuleNotFoundError: No module named 'brotli'")
chars = open(opt["unicodes-file"]).read().split()
with open(os.environ["FAKE_LOG"] + ".tool", "a") as f:
    f.write("cwd=%d chars=%d flavor=%s\n" % (len(os.listdir(".")), len(chars), opt.get("flavor")))
with open(os.environ["FAKE_LOG"] + ".chars", "w") as f:
    f.write("\n".join(chars) + "\n")
src = open([a for a in args if not a.startswith("--")][0], "rb").read()
open(opt["output-file"], "wb").write(b"wOF2 subset " + hashlib.sha256(src).hexdigest().encode())
PY
cat > "$T/mkfont.py" <<'PY'
# mkfont.py <out> <ttf|woff> [<name id>=<text>]... — an sfnt or woff file that
# holds a name table and nothing else.
import struct, sys, zlib
out, kind, entries = sys.argv[1], sys.argv[2], [a.split("=", 1) for a in sys.argv[3:]]
records, strings = b"", b""
for nid, text in entries:
    raw = text.encode("utf-16-be")
    records += struct.pack(">6H", 3, 1, 0x409, int(nid), len(raw), len(strings))
    strings += raw
table = struct.pack(">HHH", 0, len(entries), 6 + len(records)) + records + strings
if kind == "ttf":
    data = b"\0\1\0\0" + struct.pack(">4H", 1, 16, 0, 0) + struct.pack(">4sLLL", b"name", 0, 28, len(table)) + table
else:
    packed = min(zlib.compress(table), table, key=len)  # a table that would grow is stored
    data = (b"wOFF" + struct.pack(">LLHHLHHLLLLL", 0x10000, 64 + len(packed), 1, 0, 28 + len(table), 1, 0, 0, 0, 0, 0, 0)
            + struct.pack(">4sLLLL", b"name", 64, len(packed), len(table), 0) + packed)
open(out, "wb").write(data)
PY

ROUTES="$T/routes"
LOG="$T/log"
: > "$ROUTES"
: > "$LOG"
T1=ok
T2=broken
BIN="$T/bin"

route() { printf '%s\t%s\t%s\n' "$1" "$2" "$3" >> "$ROUTES"; }

# vf <args...> — sets RC; output in $T/out, errors in $T/err
vf() {
  RC=0
  env PATH="$BIN" PYTHONPATH="$T/pylib" FAKE_ROUTES="$ROUTES" FAKE_LOG="$LOG" FAKE_TOOL1="$T1" FAKE_TOOL2="$T2" \
    "$PY" "$TOOL" "$@" > "$T/out" 2> "$T/err" || RC=$?
}

# ds <name> <fonts.md line>... — a design system directory; sets D
ds() {
  D="$T/$1"
  shift
  mkdir -p "$D"
  printf ':root {\n  --font-serif: "Gowun Batang", serif;\n}\n' > "$D/tokens.css"
  { echo '# 글꼴'; echo; for l in "$@"; do printf '%s\n' "$l"; done; } > "$D/fonts.md"
}

# missed <name> <directory> <reason prefix> — the one missing record's reason
missed() {
  local got
  got=$(jget "$2" 'o["missing"][0]["reason"] if len(o["missing"]) == 1 and not o["fonts"] else o')
  if [[ "$RC" == 0 && "$got" == "$3"* ]]; then pass "$1"; else fail "$1 — 종료 ${RC}, '${got}' want '$3…' $(cat "$T/err")"; fi
}

REPO=https://raw.githubusercontent.com/google/fonts/main
CSS2='https://fonts.googleapis.com/css2?family='
PRET=https://cdn.jsdelivr.net/gh/orioncactus/pretendard@v1.3.9
GB='- Gowun Batang | 세리프 | 400 | 보통 | google | 저자 선택: 책 같은 인상'

cat > "$T/body/meta" <<'EOF'
name: "Gowun Batang"
license: "OFL"
fonts {
  name: "Gowun Batang"
  style: "normal"
  weight: 400
  copyright: "Copyright 2021 The \"Gowun\" Authors \302\251"
}
EOF
cat > "$T/body/ofl" <<'EOF'
Copyright 2021 The Gowun Batang Project Authors (https://example.com)

This Font Software is licensed under the SIL Open Font License, Version 1.1.

SIL OPEN FONT LICENSE Version 1.1

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).
EOF
printf 'gowun source' > "$T/body/gowun.ttf"
printf '@font-face { font-family: x; src: url(https://fonts.gstatic.com/s/gowun/v1/a.ttf) format("truetype"); }\n' > "$T/body/css"
route "$REPO/ofl/gowunbatang/METADATA.pb" 200 "$T/body/meta"
route "$REPO/ofl/gowunbatang/OFL.txt" 200 "$T/body/ofl"
route "${CSS2}Gowun+Batang:wght@400" 200 "$T/body/css"
route "${CSS2}Gowun+Batang:ital,wght@1,700" 200 "$T/body/css"
route https://fonts.gstatic.com/s/gowun/v1/a.ttf 200 "$T/body/gowun.ttf"

# --- google -------------------------------------------------------------------
ds g1 "$GB"
vf fetch "$D"
check "google: 종료 0" "$RC" 0
check "google: 한 글꼴이 실린다" "$(jget "$D" '(len(o["choices"]), len(o["fonts"]), len(o["missing"]))')" "(1, 1, 0)"
check "google: 선택 기록" "$(jget "$D" 'sorted(o["choices"][0].items())')" \
  "[('by', '저자 선택'), ('family', 'Gowun Batang'), ('kind', '세리프'), ('reason', '책 같은 인상'), ('source', 'google'), ('style', 'normal'), ('weight', '400')]"
F=$(jget "$D" 'o["fonts"][0]["file"]')
L=$(jget "$D" 'o["fonts"][0]["licenseFile"]')
check "google: 파일 이름은 계열·굵기·sha256 앞 12자" "$F" "fonts/gowun-batang-400-$(sha_of "$D/$F" | cut -c1-12).woff2"
check "google: 라이선스 전문 이름" "$L" "fonts/gowun-batang-LICENSE-$(sha_of "$T/body/ofl" | cut -c1-12).txt"
same "google: 라이선스 전문은 받은 바이트 그대로다" "$D/$L" "$T/body/ofl"
check "google: 기록의 주소와 라이선스" "$(jget "$D" '[o["fonts"][0][k] for k in ("url","license","licenseUrl","subset","reservedName")]')" \
  "['https://fonts.gstatic.com/s/gowun/v1/a.ttf', 'OFL', '$REPO/ofl/gowunbatang/OFL.txt', '상용 한글', '']"
check "google: 원본의 sha256" "$(jget "$D" 'o["fonts"][0]["sourceSha256"]')" "$(sha_of "$T/body/gowun.ttf")"
check "google: METADATA.pb 의 이스케이프를 푼다" "$(jget "$D" 'o["fonts"][0]["copyright"]')" 'Copyright 2021 The "Gowun" Authors ©'
if [[ "$(grep -c -- '--proto =https --max-redirs 0 --max-time 60 --max-filesize [0-9]* -o ' "$LOG")" == "$(wc -l < "$LOG" | tr -d ' ')" ]]; then
  pass "google: 모든 호출이 https 만·리다이렉트 없음·60초·크기 상한이다"
else
  fail "google: curl 인자 — $(cat "$LOG")"
fi
if grep -q -- '--max-filesize 33554432 .*gstatic' "$LOG"; then pass "google: 원본 상한은 32 MiB"; else fail "google: 원본 상한 — $(cat "$LOG")"; fi
check "줄이기: 빈 작업 디렉터리에서 woff2 로 부른다" "$(cut -d' ' -f1,3 "$LOG.tool")" "cwd=0 flavor=woff2"
check "줄이기: 글자 목록은 2,350자와 ASCII 95자를 담는다" \
  "$("$PY" -c 'import sys
got = {int(l[2:], 16) for l in open(sys.argv[1])}
print(len([c for c in got if 0xAC00 <= c <= 0xD7A3]), len([c for c in got if 0x20 <= c <= 0x7E]), all(ord(c) in got for c in "·…—“”「」₩€×→힝"))' "$LOG.chars")" "2350 95 True"
vf css "$D"
has_line "지문 줄: css 출력의 sha256 과 같고 마지막 줄이다" <(tail -n 1 "$D/tokens.css") "/* cc-fonts sha256=$(sha_of "$T/out") */"
check "css: 파일마다 한 줄" "$(wc -l < "$T/out" | tr -d ' ')" 1
case "$(cat "$T/out")" in
  '@font-face{font-family:"Gowun Batang";font-weight:400;font-style:normal;font-display:block;src:url(data:font/woff2;base64,'*') format("woff2")}') pass "css: 선언의 꼴" ;;
  *) fail "css: 선언의 꼴 — $(cat "$T/out")" ;;
esac
vf choices "$D"
check "choices: <종류> TAB <계열>" "$(cat "$T/out")" "세리프${TAB}Gowun Batang"
vf report "$D"
check "report: 알릴 것이 없으면 아무것도 내지 않는다(정의 문장은 예약 이름이 아니다)" "$(cat "$T/out")" ""

ds g2 '- Gowun Batang | 세리프 | 700 | 기울임 | google | 사람 지정: 강조'
vf fetch "$D"
check "google: 기울임은 ital 축으로 받고 이름에 italic 이 든다" "$(jget "$D" '(o["fonts"][0]["style"], "-700-italic-" in o["fonts"][0]["file"])')" "('italic', True)"

# --- pretendard ---------------------------------------------------------------
printf 'wOF2 pretendard bold subset' > "$T/body/pb"
printf 'wOF2 pretendard bold whole' > "$T/body/pbw"
cat > "$T/body/plic" <<'EOF'
Copyright (c) 2021, Kil Hyung-jin (https://example.com), with Reserved Font Name Pretendard.

This Font Software is licensed under the SIL Open Font License, Version 1.1.
EOF
route "$PRET/packages/pretendard/dist/web/static/woff2-subset/Pretendard-Bold.subset.woff2" 200 "$T/body/pb"
route "$PRET/packages/pretendard/dist/web/static/woff2/Pretendard-Bold.woff2" 200 "$T/body/pbw"
route "$PRET/LICENSE" 200 "$T/body/plic"
ds p1 '- Pretendard | 산세리프 | 700 | 보통 | pretendard | 저자 선택: 본문' '- Pretendard | 산세리프 | 700 | 기울임 | pretendard | 저자 선택: 강조'
: > "$LOG.tool"
vf fetch "$D"
same "pretendard: 배포된 서브셋을 바이트 그대로 싣는다" "$D/$(jget "$D" 'o["fonts"][0]["file"]')" "$T/body/pb"
check "pretendard: 줄이는 도구를 부르지 않는다" "$(cat "$LOG.tool")" ""
check "pretendard: 기록" "$(jget "$D" '(o["fonts"][0]["subset"], o["fonts"][0]["reservedName"], o["missing"][0]["reason"])')" \
  "('배포된 서브셋', 'Pretendard', 'pretendard 에는 기울임 파일이 없음')"
vf report "$D"
has_line "reserved: 예약 글꼴 이름 줄" "$T/out" "예약 글꼴 이름${TAB}Pretendard 700${TAB}Pretendard"
has_line "report: 받지 못함 줄" "$T/out" "받지 못함${TAB}Pretendard 700${TAB}pretendard 에는 기울임 파일이 없음"

# --- original -----------------------------------------------------------------
vf original "$D" --out "$T/orig-p"
check "original: 종료 0" "$RC" 0
same "original: pretendard 는 줄이지 않은 파일을 받는다" "$T/orig-p/pretendard-700.woff2" "$T/body/pbw"
same "original: 라이선스 전문도 둔다" "$T/orig-p/$(basename "$(jget "$D" 'o["fonts"][0]["licenseFile"]')")" "$T/body/plic"
vf original "$T/g1" --out "$T/orig-g"
same "original: google 은 기록한 주소의 원본이다" "$T/orig-g/gowun-batang-400.ttf" "$T/body/gowun.ttf"
cp "$ROUTES" "$T/routes.keep"
printf 'moved' > "$T/body/moved.ttf"
route https://fonts.gstatic.com/s/gowun/v1/a.ttf 200 "$T/body/moved.ttf"
vf original "$T/g1" --out "$T/orig-bad"
check "original: 원본이 기록과 다르면 줄을 낸다" "$RC:$(cat "$T/out")" "0:원본 받지 못함${TAB}Gowun Batang 400${TAB}받은 파일이 기록한 원본과 다름"
if [[ -e "$T/orig-bad" ]]; then fail "original: 받지 못한 글꼴의 파일이 있다"; else pass "original: 받지 못한 글꼴은 아무 파일도 두지 않는다"; fi
"$PY" - "$T/g1/fonts.json" "$T/evil" <<'PY'
import json, os, shutil, sys
shutil.copytree(os.path.dirname(sys.argv[1]), sys.argv[2])
o = json.load(open(sys.argv[1], encoding="utf-8"))
o["fonts"][0]["url"] = "https://fonts.gstatic.com/../evil"
json.dump(o, open(os.path.join(sys.argv[2], "fonts.json"), "w"))
PY
: > "$LOG"
vf original "$T/evil" --out "$T/orig-evil"
check "original: 기록의 주소도 허용 목록을 지난다" "$(cat "$T/out")$(cat "$LOG")" "원본 받지 못함${TAB}Gowun Batang 400${TAB}허용하지 않은 주소"
# off <name> — a copy of g1 whose record and fingerprint the caller sets apart; sets D
off() { D="$T/$1"; cp -R "$T/g1" "$D"; }
# unmatched <name> — `original` of D takes nothing and says why
unmatched() {
  : > "$LOG"
  vf original "$D" --out "$D-out"
  check "original: $1" "$RC:$(cat "$T/out")$(cat "$LOG")" "0:원본 받지 못함${TAB}Gowun Batang 400${TAB}글꼴 기록이 tokens.css 의 지문과 맞지 않음"
  if [[ -e "$D-out" ]]; then fail "original: $1 — --out 이 생겼다"; else pass "original: $1 — --out 을 만들지 않는다"; fi
}
cp "$T/routes.keep" "$ROUTES"
off off1; printf ':root {\n  --a: 1;\n}\n/* cc-fonts sha256=%064d */\n' 0 > "$D/tokens.css"
unmatched "지문 줄이 다르면 아무것도 받지 않는다"
off off2; printf ':root {\n  --a: 1;\n}\n' > "$D/tokens.css"
unmatched "지문 줄이 없으면 아무것도 받지 않는다"
off off3; printf 'x' >> "$D/$F"
unmatched "글꼴 파일이 기록과 다르면 아무것도 받지 않는다"
off off4; rm "$D/$F"
unmatched "글꼴 파일이 없으면 아무것도 받지 않는다"
off off5; rm "$D/$L"
vf original "$D" --out "$D-out"
check "original: 라이선스 전문의 어긋남은 글꼴마다의 까닭이다" "$RC:$(cat "$T/out")" "0:원본 받지 못함${TAB}Gowun Batang 400${TAB}라이선스 전문 파일이 없거나 기록과 다름"

# --- failures -----------------------------------------------------------------
: > "$ROUTES"
ds f1 "$GB"; vf fetch "$D"
missed "failures: 404" "$D" "라이선스를 확인하지 못함 — HTTP 404"
same "fingerprint: 실은 글꼴이 없으면 tokens.css 는 바이트 그대로다" "$D/tokens.css" <(printf ':root {\n  --font-serif: "Gowun Batang", serif;\n}\n')
if [[ -e "$D/fonts" ]]; then fail "failures: fonts/ 가 생겼다"; else pass "failures: 실은 글꼴이 없으면 fonts/ 를 만들지 않는다"; fi
vf choices "$D"
check "choices: 받지 못한 글꼴도 고른 글꼴이다" "$(cat "$T/out")" "세리프${TAB}Gowun Batang"

# broken <name> <url> <answer> <body> <reason> — the working routes with one changed
broken() {
  cp "$T/routes.keep" "$ROUTES"
  route "$2" "$3" "$4"
  ds "f-$1" "$GB"
  vf fetch "$D"
  missed "failures: $1" "$D" "$5"
}
GS=https://fonts.gstatic.com/s/gowun/v1/a.ttf
broken "시간 초과" "$GS" exit28 - "시간 초과"
head -c 33554433 /dev/zero > "$T/body/huge"
broken "크기 초과" "$GS" 200 "$T/body/huge" "크기가 33554432바이트를 넘음"
rm -f "$T/body/huge"
broken "리다이렉트 응답" "$GS" 302 "$T/body/ofl" "HTTP 302"
printf 'src: url(https://evil.example/a.ttf)\n' > "$T/body/css-evil"
broken "다른 주소를 주는 css2" "${CSS2}Gowun+Batang:wght@400" 200 "$T/body/css-evil" "css2 응답이 글꼴 주소 하나를 주지 않음"
cat "$T/body/css" "$T/body/css" > "$T/body/css-two"
broken "주소 둘을 주는 css2" "${CSS2}Gowun+Batang:wght@400" 200 "$T/body/css-two" "css2 응답이 글꼴 주소 하나를 주지 않음"
broken "라이선스 전문 없음" "$REPO/ofl/gowunbatang/OFL.txt" 404 "$T/body/ofl" "라이선스 전문을 받지 못함"
cp "$T/routes.keep" "$ROUTES"

# one <name> <line> <reason> [repo root] — one line that is not carried
one() {
  ds "o-$1" "$2"
  if [[ -n "${4:-}" ]]; then vf fetch "$D" --repo "$4"; else vf fetch "$D"; fi
  missed "failures: $1" "$D" "$3"
}
mkdir -p "$T/repo/assets/fonts" "$T/outside"
"$PY" "$T/mkfont.py" "$T/outside/x.ttf" ttf "0=x"
ln -s "$T/outside/x.ttf" "$T/repo/assets/fonts/link.ttf"
one "허용하지 않은 출처" '- Foo | 세리프 | 400 | 보통 | https://evil.example/a.woff2 | 저자 선택: x' "허용하지 않은 출처"
vf choices "$D"
check "failures: 허용하지 않은 출처는 고른 글꼴이 아니다" "$(cat "$T/out")" ""
one "레포 밖 경로" '- Foo | 세리프 | 400 | 보통 | 레포:../outside/x.ttf | 저자 선택: x' "레포 밖을 가리키는 경로" "$T/repo"
one "레포 밖 심볼릭 링크" '- Foo | 세리프 | 400 | 보통 | 레포:assets/fonts/link.ttf | 저자 선택: x' "레포 밖을 가리키는 경로" "$T/repo"
one "--repo 없는 레포 줄" '- Foo | 세리프 | 400 | 보통 | 레포:assets/fonts/x.ttf | 저자 선택: x' "레포 루트 없음"
one "글꼴이 아닌 레포 파일" '- Foo | 세리프 | 400 | 보통 | 레포:assets/readme.md | 저자 선택: x' "ttf·otf·woff·woff2 가 아님" "$T/repo"
one "칸이 모자란 줄" '- Foo | 세리프 | 400' "줄 형식이 틀림"
one "계열 이름의 따옴표" '- Fo"o | 세리프 | 400 | 보통 | google | 저자 선택: x' "줄 형식이 틀림"
one "근거가 빈 줄" '- Foo | 세리프 | 400 | 보통 | google | 저자 선택: ' "근거가 없음"
one "별표 목록" "* ${GB#- }" "줄 형식이 틀림 — 목록 줄이 아님"
one "들여쓴 목록" "  $GB" "줄 형식이 틀림 — 목록 줄이 아님"
one "산문 한 줄" '본문은 책처럼 읽히게 골랐다' "줄 형식이 틀림 — 목록 줄이 아님"
check "failures: 목록이 아닌 줄은 그 문면으로 알리고 고른 글꼴이 아니다" "$(jget "$D" '(o["missing"][0]["family"], o["choices"])')" "('본문은 책처럼 읽히게 골랐다', [])"
ds fence '```text' "$GB" '```' '   ' '## 표제' '~~~' '~~~'
vf fetch "$D"
check "failures: 빈 줄·표제·코드 울타리는 기록하지 않는다" "$RC:$(jget "$D" '(len(o["fonts"]), o["missing"])')" "0:(1, [])"
one "없음 출처" '- Foo | 세리프 | 400 | 보통 | 없음 | 사람 지정: 사내 글꼴' "허용한 출처에 없음"
vf choices "$D"
check "failures: 없음 출처도 고른 글꼴이다" "$(cat "$T/out")" "세리프${TAB}Foo"
ds five '- Menlo | 고정폭 | 400 | 보통 | 기기 | 저자 선택: 코드' "$GB" \
  '- A | 기타 | 400 | 보통 | 없음 | 사람 지정: a' '- B | 기타 | 400 | 보통 | 없음 | 사람 지정: b' \
  '- C | 기타 | 400 | 보통 | 없음 | 사람 지정: c' '- Pretendard | 산세리프 | 700 | 보통 | pretendard | 저자 선택: 본문'
vf fetch "$D"
check "failures: 기기를 빼고 다섯째는 파일 4개를 넘음" "$RC:$(jget "$D" '(len(o["choices"]), len(o["fonts"]), o["missing"][-1]["family"], o["missing"][-1]["reason"])')" \
  "0:(6, 1, 'Pretendard', '파일 4개를 넘음')"

# --- tools --------------------------------------------------------------------
BIN="$T/bin-notool"; T1=ok; T2=broken
ds t1 "$GB"; vf fetch "$D"
missed "tools: 도구 없음" "$D" "줄이는 도구를 쓸 수 없음 — "
vf report "$D"
has_line "tools: 설치 안내" "$T/out" "설치 안내${TAB}pip install fonttools brotli"
BIN="$T/bin"; T1=broken
ds t2 "$GB"; vf fetch "$D"
missed "tools: 고장 난 도구" "$D" "줄이는 도구를 쓸 수 없음 — bad interpreter"
T1=nobrotli; T2=nobrotli
ds t3 "$GB"; vf fetch "$D"
missed "tools: --help 만 되고 woff2 가 실패" "$D" "줄이는 도구를 쓸 수 없음 — ModuleNotFoundError: No module named 'brotli'"
T1=broken; T2=ok
ds t4 "$GB"; vf fetch "$D"
check "tools: 둘째 길만 성공해도 싣는다" "$RC:$(jget "$D" 'len(o["fonts"])')" "0:1"
T1=ok; T2=broken

# --- repo ---------------------------------------------------------------------
R="$T/repo"
mkdir -p "$R/sib" "$R/up/files" "$R/bare"
printf 'The project license\n\nCopyright 2020 The Project\n' > "$R/LICENSE"
"$PY" "$T/mkfont.py" "$R/sib/a.ttf" ttf "0=Copyright Name Table"
printf 'Copyright 2019 Sib, with Reserved Font Names "Sib" and "Sib Mono".\nThis Font Software is licensed under the SIL Open Font License\n' > "$R/sib/OFL.txt"
"$PY" "$T/mkfont.py" "$R/up/files/b.woff" woff "0=Copyright Woff"
printf 'Apache License\nVersion 2.0\n' > "$R/up/LICENSE.md"
"$PY" "$T/mkfont.py" "$R/bare/c.woff" woff "0=Copyright C, with Reserved Font Name Cee" "13=This Font Software is licensed under the SIL Open Font License"
printf 'wOF2 bare' > "$R/bare/d.woff2"
printf '\0\1\0\0\377\377 broken' > "$R/bare/e.ttf"
# repo_font <name> <path> — sets D
repo_font() {
  ds "$1" "- Foo | 산세리프 | 400 | 보통 | 레포:$2 | 저자 선택: x"
  vf fetch "$D" --repo "$R"
}
lic='(o["fonts"][0]["license"], o["fonts"][0]["copyright"], o["fonts"][0]["reservedName"], "licenseFile" in o["fonts"][0])'
repo_font r1 sib/a.ttf
check "repo: 곁의 라이선스 파일" "$(jget "$D" "$lic")" "('OFL', 'Copyright Name Table', 'Sib, Sib Mono', True)"
check "repo: url 대신 path" "$(jget "$D" '(o["fonts"][0]["path"], "url" in o["fonts"][0])')" "('sib/a.ttf', False)"
repo_font r2 up/files/b.woff
check "repo: 바로 위 디렉터리의 라이선스 파일" "$(jget "$D" "$lic")" "('APACHE2', 'Copyright Woff', '', True)"
repo_font r3 bare/c.woff
check "repo: 이름 테이블의 라이선스 (레포 루트의 파일은 읽지 않는다)" "$(jget "$D" "$lic")" "('OFL', 'Copyright C, with Reserved Font Name Cee', 'Cee', False)"
repo_font r4 bare/d.woff2
check "repo: 곁의 파일이 없는 woff2 는 확인 안 됨" "$(jget "$D" "$lic")" "('확인 안 됨', '', '', False)"
vf report "$D"
check "report: 라이선스 확인 안 됨 줄" "$(cat "$T/out")" "라이선스 확인 안 됨${TAB}Foo 400${TAB}bare/d.woff2"
repo_font r5 bare/e.ttf
check "repo: 깨진 이름 테이블은 확인 안 됨으로 읽는다" "$RC:$(jget "$D" "$lic")" "0:('확인 안 됨', '', '', False)"
T1=broken
repo_font r6 bare/d.woff2
check "tools: 도구가 없으면 레포 woff2 는 원본 그대로" "$(jget "$D" 'o["fonts"][0]["subset"]')" "원본 그대로"
same "tools: 원본 그대로는 바이트가 같다" "$D/$(jget "$D" 'o["fonts"][0]["file"]')" "$R/bare/d.woff2"
{ printf 'wOF2'; head -c 1048576 /dev/zero; } > "$R/bare/big.woff2"
repo_font r7 bare/big.woff2
missed "tools: 1 MiB 를 넘는 레포 woff2 는 그대로 쓰지 않는다" "$D" "줄이는 도구를 쓸 수 없음"
T1=ok
vf original "$T/r4" --out "$T/orig-r" --repo "$R"
same "original: 레포 글꼴은 레포의 파일이다" "$T/orig-r/foo-400.woff2" "$R/bare/d.woff2"
vf original "$T/r4" --out "$T/orig-r2"
check "original: --repo 없는 레포 글꼴" "$(cat "$T/out")" "원본 받지 못함${TAB}Foo 400${TAB}레포 루트 없음"
mkdir -p "$T/repo-moved/bare"
printf 'wOF2 replaced' > "$T/repo-moved/bare/d.woff2"
vf original "$T/r4" --out "$T/orig-r3" --repo "$T/repo-moved"
check "original: 기록 뒤에 바뀐 레포 글꼴" "$RC:$(cat "$T/out")" "0:원본 받지 못함${TAB}Foo 400${TAB}레포의 파일이 기록한 원본과 다름"
if [[ -e "$T/orig-r3" ]]; then fail "original: 바뀐 레포 글꼴의 파일이 있다"; else pass "original: 바뀐 레포 글꼴은 아무 파일도 두지 않는다"; fi

# --- from ---------------------------------------------------------------------
: > "$ROUTES"
ds n1 "$GB"
vf fetch "$D" --from "$T/g1"
check "from: 네트워크가 죽어도 앞선 글꼴을 유지한다" "$(jget "$D" 'len(o["fonts"])')" 1
same "from: 같은 지문이 나온다" "$D/tokens.css" "$T/g1/tokens.css"
same "from: 같은 기록이 나온다" "$D/fonts.json" "$T/g1/fonts.json"
cp "$D/tokens.css" "$T/want.css"
printf ':root {\n  --font-serif: "Gowun Batang", serif;\n}\n/* cc-fonts sha256=%064d */\n' 0 > "$D/tokens.css"
: > "$LOG"
vf fetch "$D" --from "$D"
same "from: 같은 디렉터리로 지문 줄을 다시 맞춘다" "$D/tokens.css" "$T/want.css"
check "from: 다시 맞추는 데 네트워크를 쓰지 않는다" "$(cat "$LOG")" ""
printf 'x' >> "$D/$(jget "$D" 'o["fonts"][0]["file"]')"
vf fetch "$D" --from "$D"
missed "from: 바이트가 기록과 다른 파일은 다시 받는다" "$D" "라이선스를 확인하지 못함"
check "fingerprint: 쓰지 않게 된 파일을 지운다" "$(ls "$D/fonts")" ""
if grep -q 'cc-fonts' "$D/tokens.css"; then fail "fingerprint: 실은 글꼴이 없는데 지문 줄이 남았다"; else pass "fingerprint: 실은 글꼴이 없으면 지문 줄을 지운다"; fi
printf 'mine' > "$T/g1/fonts/note.txt"
cp "$T/routes.keep" "$ROUTES"
vf fetch "$T/g1"
if [[ -f "$T/g1/fonts/note.txt" ]]; then pass "fingerprint: 도우미의 이름 꼴이 아닌 파일은 지우지 않는다"; else fail "fingerprint: 남의 파일을 지웠다"; fi

# --- place --------------------------------------------------------------------
G="$T/g1"
vf css "$G"; cp "$T/out" "$T/block"
block() { echo '<style data-cc-fonts>'; cat "$T/block"; echo '</style>'; }
# placed <name> <screen> <want> — place once, then again
placed() {
  vf place "$2" "$G"
  if [[ "$RC" == 0 ]] && cmp -s "$2" "$3"; then pass "place: $1"; else fail "place: $1 — 종료 ${RC} $(cat "$T/out" "$T/err") $(diff "$2" "$3" | cut -c1-120 | tr '\n' '|')"; fi
  vf place "$2" "$G"
  same "place: $1 — 두 번째도 같은 바이트" "$2" "$3"
}
TB='<style data-cc-tokens>
:root { --a: 1; }
</style>'
printf '<html><head>\n%s\n<title>x</title></head></html>\n' "$TB" > "$T/s1.html"
{ printf '<html><head>\n%s\n' "$TB"; block; printf '<title>x</title></head></html>\n'; } > "$T/w1.html"
cp "$T/s1.html" "$T/s1.orig"
chmod 600 "$T/s1.html"
placed "토큰 블록 바로 뒤" "$T/s1.html" "$T/w1.html"
check "place: 파일 권한을 유지한다" "$("$PY" -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$T/s1.html")" 0o600
printf '<html><head>\n<script src="./support.js"></script>\n%s\n</head><body><x-dc></x-dc></body></html>\n' "$TB" > "$T/s2.html"
{ printf '<html><head>\n<script src="./support.js"></script>\n'; block; printf '%s\n</head><body><x-dc></x-dc></body></html>\n' "$TB"; } > "$T/w2.html"
placed "DC 화면은 support.js 줄 바로 뒤" "$T/s2.html" "$T/w2.html"
printf '<html>\n<head>\n<title>x</title>\n</head></html>\n' > "$T/s3.html"
{ printf '<html>\n<head>\n'; block; printf '<title>x</title>\n</head></html>\n'; } > "$T/w3.html"
placed "토큰 블록이 없으면 head 줄 바로 뒤" "$T/s3.html" "$T/w3.html"
{ printf '<html><head>\n%s\n<style data-cc-fonts>\nold\n</style>\n<title>x</title></head></html>\n<style data-cc-fonts>\nsecond\n</style>\n' "$TB"; } > "$T/s4.html"
placed "있는 블록은 본문을 바꾸고 둘째 블록은 지운다" "$T/s4.html" "$T/w1.html"
vf place "$T/s1.html" "$T/f1"
check "place: 실은 글꼴이 없는 디렉터리도 종료 0" "$RC" 0
same "place: 실은 글꼴이 없으면 블록을 지운다" "$T/s1.html" "$T/s1.orig"
printf '<div>no head</div>\n' > "$T/s5.html"
cp "$T/s5.html" "$T/s5.orig"
vf place "$T/s5.html" "$G"
if [[ "$RC" == 1 && "$(cat "$T/out")" == "배치 실패 — "* ]]; then pass "place: 자리가 없으면 종료 1"; else fail "place: 자리 없음 — 종료 ${RC} $(cat "$T/out")"; fi
same "place: 자리가 없으면 화면은 그대로다" "$T/s5.html" "$T/s5.orig"

# --- fingerprint --------------------------------------------------------------
ds fp1 "$GB"
{ printf '/* cc-fonts sha256=abc */\n'; cat "$D/tokens.css"; } > "$T/fp.css"
cp "$T/fp.css" "$D/tokens.css"
vf fetch "$D"
same "fingerprint: 저자가 쓴 지문 줄은 지우고 끝에 다시 쓴다" "$D/tokens.css" "$G/tokens.css"

# --- usage --------------------------------------------------------------------
# bad <name> <args...>
bad() { local n=$1; shift; vf "$@"; check "usage: $n 은 2" "$RC" 2; }
mkdir -p "$T/u1" "$T/u2" "$T/u3"
printf 'x\n' > "$T/u1/tokens.css"
printf 'x\n' > "$T/u2/fonts.md"
printf '{broken' > "$T/u3/fonts.json"
bad "fonts.md 없는 fetch" fetch "$T/u1"
bad "tokens.css 없는 fetch" fetch "$T/u2"
bad "없는 디렉터리" fetch "$T/none"
bad "모르는 하위 명령" frob "$G"
bad "--out 없는 original" original "$G"
cp -R "$G" "$T/u4"
rm "$T/u4/tokens.css"
bad "tokens.css 없는 original" original "$T/u4" --out "$T/u4-out"
bad "깨진 fonts.json 의 choices" choices "$T/u3"
bad "깨진 fonts.json 의 css" css "$T/u3"
bad "없는 화면의 place" place "$T/none.html" "$G"
vf choices "$T/u1"
check "choices: fonts.json 이 없으면 아무것도 내지 않는다" "$RC:$(cat "$T/out")" "0:"

echo "test-visual-fonts: $passed passed, $failures failed"
[[ "$failures" -eq 0 ]]
