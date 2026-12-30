#!/usr/bin/env bash
#
# test-visual-asset.sh — the asset helper of the visual design skills
# (plugins/cc-cmds/orchestrator/visual-asset.sh) takes, renders, places and
# collapses Recraft assets as its header says, with no network.
#
# A fake `curl` first on PATH answers every fetch: it writes the body file
# named by FAKE_BODY to the `-o` path, prints `FAKE_CODE<TAB>FAKE_CTYPE` as the
# `-w` output, and fails with 63 the way curl does when the body is larger than
# `--max-filesize`. It also records its arguments, so the suite sees the https,
# redirect and size limits the helper asks for.
#
# Cases:
#   fetch-ok      an SVG and a webp from the Recraft host are kept as
#                 `<slug>.asset-<id>.<ext>` under the document's base, and the
#                 one output line carries id, extension, size and sha256
#   fetch-args    curl is called with https only, no redirect and the 10 MiB
#                 size limit
#   fetch-host    a URL off the Recraft host is refused before curl runs
#   fetch-type    a content type outside the four image types is refused;
#                 parameters after `;` and the case of the type are ignored
#   fetch-http    an answer other than HTTP 200 is refused
#   fetch-size    a body above 10 MiB is refused (curl's own limit), and a
#                 raster above 1 MiB is refused by the helper
#   fetch-svg     an SVG with an external reference, a script, a
#                 foreignObject, an event attribute, a `javascript:` value or
#                 the marker text is refused and nothing is written
#   fetch-ext     a second file of the same id with another extension is
#                 refused
#   fetch-id      a malformed asset id is a usage error (exit 2)
#   render        an SVG renders as its bytes, a raster as one `<img>` line
#                 with a base64 `data:` URI
#   place         a marker line expands with its indentation, a second place
#                 leaves the file byte for byte, a region whose bytes or
#                 sha256 differ is exit 1 and unwritten, and a missing asset
#                 file is exit 1
#   collapse      every region folds back into its marker line, the collapse
#                 of a placed screen equals the screen before place, an
#                 unpaired region is exit 1, a font block keeps its opening and
#                 closing line and loses what is between, and an opening line
#                 with no closing line loses nothing
#
# Usage:
#   bash scripts/test-visual-asset.sh
#
# Exit codes:
#   0 — every case passed
#   1 — at least one case failed
#   2 — the suite could not run (missing helper)
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike.

set -euo pipefail

# The suite clears the inherited pipeline names, as the other visual suites do.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ASSET="$repo_root/plugins/cc-cmds/orchestrator/visual-asset.sh"
CHECK="$repo_root/plugins/cc-cmds/orchestrator/visual-check.sh"

for need in "$ASSET" "$CHECK"; do
  if [[ ! -f "$need" ]]; then
    echo "test-visual-asset: missing $need" >&2
    exit 2
  fi
done

passed=0
failures=0
pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/test-visual-asset.XXXXXX")
trap 'rm -rf "$T"' EXIT
T=$(cd -P "$T" && pwd -P)

sha_of() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else sha256sum "$1" | awk '{print $1}'; fi
}

# has_entry <dir> <glob> — true when a name in the directory matches the glob.
has_entry() {
  local f
  for f in "$1"/$2; do
    [ -e "$f" ] && return 0
  done
  return 1
}

# --- the fake curl ------------------------------------------------------------
mkdir -p "$T/bin"
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
out='' max=''
printf '%s\n' "$*" >> "$FAKE_LOG"
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift 2 ;;
    --max-filesize) max=$2; shift 2 ;;
    -w|--proto|--max-redirs|--max-time) shift 2 ;;
    *) shift ;;
  esac
done
size=$(wc -c < "$FAKE_BODY" | tr -d ' ')
if [ -n "$max" ] && [ "$size" -gt "$max" ]; then
  echo "curl: (63) Maximum file size exceeded" >&2
  exit 63
fi
cat "$FAKE_BODY" > "$out"
printf '%s\t%s' "${FAKE_CODE:-200}" "$FAKE_CTYPE"
EOF
chmod +x "$T/bin/curl"
FAKE_LOG="$T/curl.log"
export FAKE_LOG
: > "$FAKE_LOG"

# --- a design document in a git tree ------------------------------------------
R="$T/repo"
mkdir -p "$R/docs"
( cd "$R" && git init -q . )
DOC="$R/docs/feature.md"
printf '# feature\n' > "$DOC"
VD="$R/docs/visual"
URL='https://img.recraft.ai/abc/raw:1/plain/abs://prod/images/x'

# fetch <id> <body> <ctype> [code] [url] — sets RC and OUT.
fetch() {
  local id=$1 body=$2 ctype=$3 code=${4:-200} url=${5:-$URL}
  RC=0
  OUT=$(PATH="$T/bin:$PATH" FAKE_BODY="$body" FAKE_CTYPE="$ctype" FAKE_CODE="$code" \
    bash "$ASSET" fetch "$DOC" "$id" "$url" 2> "$T/fetch.err") || RC=$?
}

cat > "$T/ok.svg" <<'EOF'
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><path fill="#123456" d="M0 0h10v10z"/></svg>
EOF
printf 'RIFF\0\0\0\0WEBPVP8 fake' > "$T/ok.webp"

# --- fetch-ok -----------------------------------------------------------------
fetch logo-1 "$T/ok.svg" 'image/svg+xml'
want="자산 logo-1 svg $(wc -c < "$T/ok.svg" | tr -d ' ') sha256 $(sha_of "$T/ok.svg")"
if [ "$RC" = 0 ] && [ "$OUT" = "$want" ] && cmp -s "$T/ok.svg" "$VD/docs-feature.asset-logo-1.svg"; then
  pass "fetch-ok SVG 를 자산 자리에 두고 한 줄을 낸다"
else
  fail "fetch-ok SVG — 종료 ${RC}, 출력 「${OUT}」"
fi
fetch photo-1 "$T/ok.webp" 'Image/WEBP; charset=binary'
if [ "$RC" = 0 ] && cmp -s "$T/ok.webp" "$VD/docs-feature.asset-photo-1.webp"; then
  pass "fetch-ok webp 를 받고 형식의 매개변수·대소문자를 무시한다"
else
  fail "fetch-ok webp — 종료 ${RC}, 출력 「${OUT}」"
fi
if has_entry "$VD" '*.part.*'; then
  fail "fetch-ok 임시 파일이 남았다"
else
  pass "fetch-ok 임시 파일이 남지 않는다"
fi

# --- fetch-args ---------------------------------------------------------------
args=$(sed -n 1p "$FAKE_LOG")
case "$args" in
  *"--proto =https"*"--max-redirs 0"*"--max-filesize 10485760"*) pass "fetch-args https 만·리다이렉트 없음·10 MiB 상한으로 부른다" ;;
  *) fail "fetch-args curl 인자 「${args}」" ;;
esac

# --- fetch-host ---------------------------------------------------------------
: > "$FAKE_LOG"
fetch other-1 "$T/ok.svg" 'image/svg+xml' 200 'https://example.com/x.svg'
if [ "$RC" = 1 ] && [[ "$OUT" == "자산 거절 — 허용 호스트 밖"* ]] && [ ! -s "$FAKE_LOG" ] && [ ! -e "$VD/docs-feature.asset-other-1.svg" ]; then
  pass "fetch-host 다른 호스트는 curl 전에 거절한다"
else
  fail "fetch-host — 종료 ${RC}, 출력 「${OUT}」"
fi
fetch other-1 "$T/ok.svg" 'image/svg+xml' 200 'http://img.recraft.ai/x'
[ "$RC" = 1 ] && pass "fetch-host http 는 거절한다" || fail "fetch-host http — 종료 ${RC}"

# --- fetch-type ---------------------------------------------------------------
fetch type-1 "$T/ok.svg" 'text/html'
if [ "$RC" = 1 ] && [[ "$OUT" == "자산 거절 — 내용 형식 text/html"* ]] && ! has_entry "$VD" '*type-1*'; then
  pass "fetch-type 네 형식 밖은 거절하고 아무것도 남기지 않는다"
else
  fail "fetch-type — 종료 ${RC}, 출력 「${OUT}」"
fi

# --- fetch-http ---------------------------------------------------------------
fetch http-1 "$T/ok.svg" 'image/svg+xml' 404
[ "$RC" = 1 ] && [ "$OUT" = "자산 거절 — HTTP 404" ] && pass "fetch-http 200 밖은 거절한다" || fail "fetch-http — 종료 ${RC}, 출력 「${OUT}」"

# --- fetch-size ---------------------------------------------------------------
head -c 10485761 /dev/zero > "$T/big.png"
fetch big-1 "$T/big.png" 'image/png'
[ "$RC" = 1 ] && [ "$OUT" = "자산 거절 — 받기 실패 (curl 종료 63)" ] && pass "fetch-size 10 MiB 초과는 curl 상한으로 거절한다" || fail "fetch-size 10 MiB — 종료 ${RC}, 출력 「${OUT}」"
head -c 1048577 /dev/zero > "$T/mid.png"
fetch mid-1 "$T/mid.png" 'image/png'
if [ "$RC" = 1 ] && [[ "$OUT" == "자산 거절 — 래스터 1048577바이트"* ]] && ! has_entry "$VD" '*mid-1*'; then
  pass "fetch-size 1 MiB 를 넘는 래스터는 거절한다"
else
  fail "fetch-size 래스터 — 종료 ${RC}, 출력 「${OUT}」"
fi
head -c 1048576 /dev/zero > "$T/edge.png"
fetch edge-1 "$T/edge.png" 'image/png'
[ "$RC" = 0 ] && pass "fetch-size 1 MiB 정확히는 받는다" || fail "fetch-size 1 MiB 경계 — 종료 ${RC}, 출력 「${OUT}」"

# --- fetch-svg ----------------------------------------------------------------
n=0
for body in \
  '<svg xmlns="http://www.w3.org/2000/svg"><image href="https://evil.example/x.png"/></svg>' \
  '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>' \
  '<svg xmlns="http://www.w3.org/2000/svg"><foreignObject><div/></foreignObject></svg>' \
  '<svg xmlns="http://www.w3.org/2000/svg"><rect onLoad="x()"/></svg>' \
  '<svg xmlns="http://www.w3.org/2000/svg"><a href="JavaScript:x()"><rect/></a></svg>' \
  '<svg xmlns="http://www.w3.org/2000/svg"><!-- cc-asset:x --></svg>'; do
  n=$((n + 1))
  printf '%s\n' "$body" > "$T/bad$n.svg"
  fetch "bad-$n" "$T/bad$n.svg" 'image/svg+xml'
  if [ "$RC" = 1 ] && [[ "$OUT" == "자산 거절 — SVG "* ]] && ! has_entry "$VD" "*asset-bad-$n*"; then
    pass "fetch-svg 위험한 SVG ${n} 을 거절하고 쓰지 않는다"
  else
    fail "fetch-svg ${n} — 종료 ${RC}, 출력 「${OUT}」"
  fi
done

# --- fetch-ext ----------------------------------------------------------------
fetch logo-1 "$T/ok.webp" 'image/webp'
if [ "$RC" = 1 ] && [[ "$OUT" == "자산 거절 — 같은 자산 id 의 다른 확장자"* ]] && [ ! -e "$VD/docs-feature.asset-logo-1.webp" ]; then
  pass "fetch-ext 같은 id 의 다른 확장자는 거절한다"
else
  fail "fetch-ext — 종료 ${RC}, 출력 「${OUT}」"
fi

# --- fetch-id -----------------------------------------------------------------
fetch 'Bad_Id' "$T/ok.svg" 'image/svg+xml'
[ "$RC" = 2 ] && pass "fetch-id 잘못된 자산 id 는 종료 2" || fail "fetch-id — 종료 ${RC}"

# --- render -------------------------------------------------------------------
if bash "$ASSET" render "$VD/docs-feature.asset-logo-1.svg" > "$T/r.svg" && cmp -s "$T/r.svg" "$T/ok.svg"; then
  pass "render SVG 는 바이트 그대로"
else
  fail "render SVG"
fi
bash "$ASSET" render "$VD/docs-feature.asset-photo-1.webp" > "$T/r.webp"
want="<img alt=\"\" src=\"data:image/webp;base64,$(base64 < "$T/ok.webp" | tr -d '\n\r')\">"
if [ "$(wc -l < "$T/r.webp" | tr -d ' ')" = 1 ] && [ "$(cat "$T/r.webp")" = "$want" ]; then
  pass "render 래스터는 data: URI 를 담은 img 한 줄"
else
  fail "render 래스터 — 「$(head -c 80 "$T/r.webp")」"
fi

# --- place --------------------------------------------------------------------
SCR="$VD/docs-feature.home.html"
cat > "$SCR" <<'EOF'
<html><body>
  <div class="logo">
    <!-- cc-asset:logo-1 -->
  </div>
<!-- cc-asset:photo-1 -->
</body></html>
EOF
cp "$SCR" "$T/before.html"
rc=0; bash "$ASSET" place "$SCR" "$DOC" > "$T/place.out" 2>&1 || rc=$?
sl=$(sha_of "$VD/docs-feature.asset-logo-1.svg")
if [ "$rc" = 0 ] \
  && grep -qxF "    <!-- cc-asset:logo-1 시작 sha256=$sl -->" "$SCR" \
  && grep -qxF "    <!-- cc-asset:logo-1 끝 -->" "$SCR" \
  && grep -qF '<path fill="#123456"' "$SCR" \
  && grep -qF 'data:image/webp;base64,' "$SCR" \
  && ! grep -qE '^[[:space:]]*<!-- cc-asset:[a-z0-9-]+ -->$' "$SCR"; then
  pass "place 표지 줄을 들여쓰기를 지켜 펼친다"
else
  fail "place 펼침 — 종료 ${rc}: $(cat "$T/place.out")"
fi
cp "$SCR" "$T/placed.html"
rc=0; bash "$ASSET" place "$SCR" "$DOC" > "$T/place.out" 2>&1 || rc=$?
[ "$rc" = 0 ] && cmp -s "$SCR" "$T/placed.html" && pass "place 두 번째 배치는 바이트를 바꾸지 않는다" || fail "place 멱등 — 종료 ${rc}"

# The machine check exempts the region and finds nothing else in it.
rc=0; bash "$CHECK" scan "$SCR" > "$T/scan.out" 2>&1 || rc=$?
if grep -qE '^(asset-region|token-color) ' "$T/scan.out"; then
  fail "place 뒤 scan 이 자산 영역에서 발견을 낸다: $(grep -m 2 -E '^(asset-region|token-color) ' "$T/scan.out")"
else
  pass "place 뒤 scan 은 자산 영역에 asset-region·token-color 를 내지 않는다"
fi

awk '{ if (index($0, "<path fill=\"#123456\"") > 0) sub(/#123456/, "#654321"); print }' "$T/placed.html" > "$T/drift.html"
cp "$T/drift.html" "$T/drift.keep"
rc=0; out=$(bash "$ASSET" place "$T/drift.html" "$DOC" 2>&1) || rc=$?
# A screen outside the visual directory resolves its asset through the document.
if [ "$rc" = 1 ] && [[ "$out" == "배치 실패 — "*"바이트가 자산과 다르다"* ]] && cmp -s "$T/drift.html" "$T/drift.keep"; then
  pass "place 바이트가 다른 영역은 종료 1, 쓰지 않는다"
else
  fail "place 다른 바이트 — 종료 ${rc}, 출력 「${out}」"
fi
awk -v s="$sl" '{ gsub(s, "0000000000000000000000000000000000000000000000000000000000000000"); print }' "$T/placed.html" > "$T/badsha.html"
rc=0; out=$(bash "$ASSET" place "$T/badsha.html" "$DOC" 2>&1) || rc=$?
[ "$rc" = 1 ] && [[ "$out" == *"sha256 이 자산 파일과 다르다"* ]] && pass "place sha256 이 다른 영역은 종료 1" || fail "place 다른 sha256 — 종료 ${rc}, 출력 「${out}」"
printf '<!-- cc-asset:none-1 -->\n' > "$T/none.html"
rc=0; out=$(bash "$ASSET" place "$T/none.html" "$DOC" 2>&1) || rc=$?
[ "$rc" = 1 ] && [[ "$out" == *"자산 파일 없음 (none-1)"* ]] && pass "place 자산 파일이 없는 표지는 종료 1" || fail "place 없는 자산 — 종료 ${rc}, 출력 「${out}」"

# --- collapse -----------------------------------------------------------------
rc=0; bash "$ASSET" collapse "$SCR" "$T/folded.html" > "$T/collapse.out" 2>&1 || rc=$?
if [ "$rc" = 0 ] && cmp -s "$T/folded.html" "$T/before.html"; then
  pass "collapse 배치한 화면을 배치 전 바이트로 되접는다"
else
  fail "collapse — 종료 ${rc}: $(cat "$T/collapse.out")"
fi
grep -v ' 끝 -->' "$T/placed.html" > "$T/open.html"
rc=0; out=$(bash "$ASSET" collapse "$T/open.html" "$T/open.out" 2>&1) || rc=$?
if [ "$rc" = 1 ] && [[ "$out" == "접기 실패 — "* ]] && [ ! -e "$T/open.out" ]; then
  pass "collapse 짝이 맞지 않는 영역은 종료 1, 출력을 쓰지 않는다"
else
  fail "collapse 짝 없음 — 종료 ${rc}, 출력 「${out}」"
fi
# with_fonts <screen> <body line>... — the screen with a font block after line 1
with_fonts() {
  local src=$1
  shift
  sed -n 1p "$src"
  echo '  <style data-cc-fonts>'
  [ $# -eq 0 ] || printf '%s\n' "$@"
  echo '</style>'
  sed '1d' "$src"
}
with_fonts "$T/placed.html" '@font-face{src:url(data:font/woff2;base64,d09GMgFONT)}' '@font-face{src:url(data:font/woff2;base64,d09GMgTWO)}' > "$T/font.html"
with_fonts "$T/before.html" > "$T/font.want"
rc=0; bash "$ASSET" collapse "$T/font.html" "$T/font.out" > "$T/collapse.out" 2>&1 || rc=$?
if [ "$rc" = 0 ] && cmp -s "$T/font.out" "$T/font.want"; then
  pass "collapse 글꼴 블록은 여는 줄과 닫는 줄만 남기고 자산 영역도 접는다"
else
  fail "collapse 글꼴 블록 — 종료 ${rc}: $(cat "$T/collapse.out")"
fi
printf '%s\n' '<html><head>' '<style data-cc-fonts>' '@font-face{}</style>' '<p>x</p>' > "$T/font-open.html"
rc=0; bash "$ASSET" collapse "$T/font-open.html" "$T/font-open.out" > "$T/collapse.out" 2>&1 || rc=$?
[ "$rc" = 0 ] && cmp -s "$T/font-open.out" "$T/font-open.html" && pass "collapse 닫는 줄이 없는 여는 줄은 건드리지 않는다" || fail "collapse 닫히지 않은 글꼴 블록 — 종료 ${rc}"

# --- usage --------------------------------------------------------------------
rc=0; bash "$ASSET" nope > /dev/null 2>&1 || rc=$?
[ "$rc" = 2 ] && pass "알 수 없는 하위 명령은 종료 2" || fail "알 수 없는 하위 명령 — 종료 ${rc}"

echo "passed=${passed} failures=${failures}"
[ "$failures" = 0 ] || exit 1
exit 0
