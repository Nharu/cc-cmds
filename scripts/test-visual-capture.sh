#!/usr/bin/env bash
# Executable specification of plugins/cc-cmds/orchestrator/visual-capture.sh.
#
# A stub directory first on PATH holds a fake for every name the helper looks
# up (google-chrome, chromium, chromium-browser, chrome). With a fake under one
# name only, a real browser under an earlier name anywhere on PATH (a CI runner
# with Chrome preinstalled, a development host with Homebrew chromium) would
# be found first, because the lookup scans the whole PATH for each name in
# turn. Each fake records its own name and argv and writes a PNG.
#
# Cases:
#   argv       --headless, --proxy-server=127.0.0.1:9 and a --screenshot= path
#              outside every git tree; the first name in lookup order is the
#              one called; the file:// URL is the path percent-encoded
#   url encoding  a screen under a directory whose name holds `#`, a space
#              and Hangul is opened at a URL with `%23`, `%20` and the
#              Hangul bytes as upper-case `%XX`, equal to Python's
#              urllib.parse.quote of the path
#   timeout    a browser that never exits is killed at the time limit and the
#              result is `비교 안 함`
#   out guard  an --out inside a git tree is a usage error
#   app        a loopback server is started, the browser fetches index.html
#              from it under the same closed proxy and no bypass list, and the
#              port is closed afterwards (lsof)
#   narrow width  below 500 wide, `ref` and `app` open a wrapper page whose one
#              iframe holds the original URL at the requested width and height,
#              and the wrapper is gone afterwards, a timeout included; at 500
#              both open the original URL directly
#   url        a public address is opened without the closed proxy; an address
#              that is not http(s), carries user information, has no host or
#              holds a character a URL may not hold is a usage error that does
#              not repeat the address, and so is any address inside a run
#   narrow frame  under a width of 500 `url`, `ref` and `app` open a temporary
#              page with one iframe of the requested size, deleted afterwards; at
#              500 the target itself is opened
#   no index   --root without index.html is `비교 안 함`
#   no Chrome  nothing on PATH and no macOS application path is
#              `비교 안 함 — Chrome 없음`
#   real render  with the real Chrome (no stub on PATH): a screen whose head
#              holds the token block filled from the visual-check fixture
#              tokens.css (first checked clean by `visual-check.sh scan
#              --tokens`) and the same screen without the block are captured;
#              the decoded PNG pixel is the background token's colour for the
#              first and white for the second; and a screen that paints itself
#              green only at a viewport width of 390 comes out green at 390x300
#              through `ref` and, served from the loopback, through `app`
#   real narrow render  with the real Chrome: a page taller than the capture,
#              with a bar on its right edge, a band that a `max-width: 450px`
#              query recolours and a bar fixed to the viewport's bottom, is laid
#              out at 390 wide by `ref` (900 and 2400 high) and by `app`; at 500
#              wide the right edge and the bottom are in the image too
#   font render  a repository font whose `가` is a full square, carried by
#              `visual-fonts.py fetch` and `place`: the screen is clean for
#              `scan --tokens` and the letter paints every pixel looked at; the
#              same screen without the font does not
#
# python3, lsof and a real Chrome are required; there is no skipping branch.
# When the helper finds no Chrome for the real render case, the suite ends
# with exit 2; any other `비교 안 함` there is a failure.
#
# Usage:
#   bash scripts/test-visual-capture.sh
#
# Exit codes:
#   0 — every case passed
#   1 — at least one case failed
#   2 — the suite could not run (missing helper, python3, lsof or Chrome)
#
# Compatibility: bash 3.2 (macOS) — no associative arrays, no `mapfile`; BSD
# and GNU userland alike.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
CAPTURE="$repo_root/plugins/cc-cmds/orchestrator/visual-capture.sh"
CHECK="$repo_root/plugins/cc-cmds/orchestrator/visual-check.sh"
TOKENS="$repo_root/tests/fixtures/visual-check/tokens.css"
# shellcheck source=wait-fixture.sh
. "$repo_root/scripts/wait-fixture.sh"

for need in "$CAPTURE" "$CHECK" "$TOKENS"; do
  [[ -f "$need" ]] || { echo "test-visual-capture: missing $need" >&2; exit 2; }
done
for tool in python3 lsof; do
  command -v "$tool" >/dev/null 2>&1 || { echo "test-visual-capture: $tool 이 없다 — 이 시험은 건너뛰지 않는다" >&2; exit 2; }
done

passed=0
failures=0
pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

T=$(mktemp -d "${TMPDIR:-/tmp}/test-visual-capture.XXXXXX")
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/stub" "$T/out" "$T/site"
cat > "$T/stub/google-chrome" <<'STUB'
#!/usr/bin/env bash
log="${FAKE_CHROME_LOG:?}"
{ echo "name=$(basename "$0")"; echo "pid=$$"; for a in "$@"; do echo "arg=$a"; done; } >> "$log"
png=''
url=''
for a in "$@"; do
  case "$a" in --screenshot=*) png=${a#--screenshot=} ;; esac
  url=$a
done
# The helper removes its wrapper page when it ends, so keep a copy of it.
case "$url" in
  file://*/visual-capture-frame.*)
    python3 -I -c 'import shutil, sys, urllib.parse as p
shutil.copyfile(p.unquote(sys.argv[1][len("file://"):]), sys.argv[2])' "$url" "$log.frame"
    ;;
esac
case "${FAKE_CHROME_MODE:-ok}" in
  # Never ends by itself before this suite's shell is gone: only the helper's
  # time limit can end it.
  hang) while kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 1; done; exit 0 ;;
  fetch)
    python3 -I -c 'import sys, urllib.request as u
o = u.build_opener(u.ProxyHandler({}))
print("status=%d" % o.open(sys.argv[1], timeout=5).status)' "$url" >> "$log"
    ;;
  copy) cp "${url#file://}" "${FAKE_CHROME_COPY:?}" ;;
esac
printf '\211PNG\r\n\032\n' > "$png"
STUB
chmod +x "$T/stub/google-chrome"
for n in chromium chromium-browser chrome; do
  cp "$T/stub/google-chrome" "$T/stub/$n"
done

printf '%s\n' '<!doctype html><p>ref</p>' > "$T/site/screen.html"
LOG="$T/chrome.log"

# file_url <path> — the URL the helper must open, by an independent encoder:
# letters, digits and `_ . - ~` (Python's always-safe set) and `/` stay.
file_url() {
  python3 -I -c 'import os, sys, urllib.parse as p; print("file://" + p.quote(os.fsencode(sys.argv[1]), safe="/"))' "$1"
}

cap() { # <mode> <args...> — output in $T/cap.out, status in $RC
  local mode=$1
  shift
  RC=0
  : > "$LOG"
  env PATH="$T/stub:$PATH" FAKE_CHROME_LOG="$LOG" FAKE_CHROME_MODE="$mode" \
    bash "$CAPTURE" "$@" > "$T/cap.out" 2>&1 || RC=$?
}

# --- argv ---------------------------------------------------------------------
cap ok ref "$T/site/screen.html" --out "$T/out" --size 800x600
[ "$RC" = 0 ] && grep -qxF "찍음 $T/out/ref.png" "$T/cap.out" && pass "ref: 찍고 경로를 알린다" || fail "ref = ${RC} $(cat "$T/cap.out")"
[ -s "$T/out/ref.png" ] && pass "ref: --out 아래에 PNG 가 생긴다" || fail "ref PNG 가 없다"
grep -qxF 'name=google-chrome' "$LOG" && pass "탐색 순서의 첫 이름(google-chrome)이 불린다" || fail "불린 이름 = $(grep '^name=' "$LOG")"
grep -qxF 'arg=--headless=new' "$LOG" && pass "argv 에 --headless=new" || fail "argv 에 --headless 가 없다"
grep -qxF 'arg=--proxy-server=127.0.0.1:9' "$LOG" && pass "argv 에 --proxy-server=127.0.0.1:9" || fail "argv 에 닫힌 프록시가 없다"
grep -qxF "arg=--screenshot=$T/out/ref.png" "$LOG" && pass "argv 의 --screenshot= 은 트리 밖 --out 아래" || fail "argv 의 --screenshot= = $(grep -- '--screenshot=' "$LOG")"
grep -qxF 'arg=--window-size=800,600' "$LOG" && pass "argv 의 --window-size 는 --size 를 따른다" || fail "argv 의 --window-size = $(grep -- '--window-size' "$LOG")"
grep -qxF "arg=$(file_url "$T/site/screen.html")" "$LOG" && pass "ref 는 file:// 로 연다" || fail "ref URL = $(tail -n 1 "$LOG")"
prof=$(sed -nE 's/^arg=--user-data-dir=(.*)$/\1/p' "$LOG")
[ -n "$prof" ] && [ ! -e "$prof" ] && pass "버린 프로필 디렉터리는 끝나면 지운다" || fail "프로필 디렉터리가 남았다: ${prof}"

# --- url encoding -------------------------------------------------------------
odd="$T/x#1 한"
mkdir -p "$odd"
cp "$T/site/screen.html" "$odd/screen.html"
cap ok ref "$odd/screen.html" --out "$T/out"
url=$(sed -nE 's/^arg=(file:.*)$/\1/p' "$LOG" | tail -n 1)
[ "$RC" = 0 ] && pass "url encoding: # 과 공백이 든 디렉터리의 화면도 찍는다" || fail "url encoding = ${RC} $(cat "$T/cap.out")"
case "$url" in
  *'/x%231%20%ED%95%9C/screen.html') pass "url encoding: # → %23, 공백 → %20, 한글은 바이트마다 대문자 %XX" ;;
  *) fail "url encoding: URL = ${url}" ;;
esac
[ "$url" = "$(file_url "$odd/screen.html")" ] && pass "url encoding: 독립 인코더(urllib.parse.quote)와 같은 주소" || fail "url encoding: ${url} ≠ $(file_url "$odd/screen.html")"

# --- timeout ------------------------------------------------------------------
cap hang ref "$T/site/screen.html" --out "$T/out" --timeout 1
[ "$RC" = 1 ] && grep -q '^비교 안 함 — Chrome 이 1초 안에 끝나지 않아 멈췄다' "$T/cap.out" \
  && pass "제한 시간을 넘으면 비교 안 함" || fail "timeout = ${RC} $(cat "$T/cap.out")"
hp=$(sed -nE 's/^pid=([0-9]+)$/\1/p' "$LOG" | sed -n '1p')
if [ -n "$hp" ] && kill -0 "$hp" 2>/dev/null; then
  fail "제한 시간을 넘은 브라우저가 살아 있다 (pid ${hp})"
  kill -KILL "$hp" 2>/dev/null || true
else
  pass "제한 시간을 넘은 브라우저는 죽인다"
fi

# --- out guard ----------------------------------------------------------------
mkdir -p "$T/repo"
(cd "$T/repo" && git init -q)
cap ok ref "$T/site/screen.html" --out "$T/repo"
[ "$RC" = 2 ] && grep -q 'git 트리 밖이어야 한다' "$T/cap.out" && pass "git 트리 안 --out 은 사용 오류" || fail "트리 안 --out = ${RC}"

# --- app ----------------------------------------------------------------------
printf '%s\n' '<!doctype html><p>app</p>' > "$T/site/index.html"
cap fetch app --root "$T/site" --out "$T/out" --timeout 20
[ "$RC" = 0 ] && grep -qxF "찍음 $T/out/app.png" "$T/cap.out" && pass "app: 찍고 경로를 알린다" || fail "app = ${RC} $(cat "$T/cap.out")"
port=$(sed -nE 's/^서버 127\.0\.0\.1:([0-9]+)$/\1/p' "$T/cap.out")
grep -qxF "arg=http://127.0.0.1:${port}/index.html" "$LOG" && pass "app: 루프백 서버의 index.html 을 연다" || fail "app URL = $(tail -n 2 "$LOG")"
grep -qxF 'status=200' "$LOG" && pass "app: 브라우저가 루프백 서버에서 200 을 받았다" || fail "app 서버 응답 = $(grep status "$LOG" || echo 없음)"
# app 도 ref 와 같은 닫힌 프록시로 뜨고 루프백 우회 목록을 따로 싣지 않는다 — 실제
# Chrome 에서 127.0.0.1 은 그 플래그 없이 프록시를 우회해 찍혔고, 루프백이 아닌
# 호스트로 가는 img·fetch 는 같은 argv 에서 막혔다.
grep -qxF 'arg=--proxy-server=127.0.0.1:9' "$LOG" && pass "app: argv 에 --proxy-server=127.0.0.1:9" || fail "app argv 에 닫힌 프록시가 없다"
if grep -q '^arg=--proxy-bypass-list' "$LOG"; then
  fail "app: argv 에 --proxy-bypass-list 가 있다 — $(grep '^arg=--proxy-bypass-list' "$LOG")"
else
  pass "app: argv 에 루프백 우회 목록을 따로 싣지 않는다"
fi
for flag in --disable-background-networking --disable-component-update --disable-sync --no-first-run; do
  grep -qxF "arg=$flag" "$LOG" && pass "app: argv 에 $flag" || fail "app argv 에 $flag 가 없다"
done
if [ -n "$port" ] && lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
  fail "app: 끝난 뒤에도 포트 ${port} 가 열려 있다"
else
  [ -n "$port" ] && pass "app: 끝나면 서버를 내린다 (포트 ${port} 닫힘)" || fail "app 출력에 포트가 없다"
fi

# --- narrow width -------------------------------------------------------------
# The helper's temporary directory is one of this suite's own, so a wrapper left
# behind is seen, and its name needs encoding like a screen's path does.
NTMP="$T/tmp #한"
mkdir -p "$NTMP"
ncap() { # <mode> <args...> — cap with TMPDIR at $NTMP and no earlier wrapper copy
  rm -f "$LOG.frame"
  local TMPDIR="$NTMP"
  export TMPDIR
  cap "$@"
}
frame() { # the kept wrapper's iframes, one `<src> <width> <height>` line each
  [ -f "$LOG.frame" ] || { echo '감싸는 HTML 을 열지 않았다'; return 0; }
  python3 -I -c 'import html.parser, sys
class P(html.parser.HTMLParser):
    def handle_starttag(self, tag, attrs):
        if tag == "iframe":
            d = dict(attrs)
            print(d.get("src"), d.get("width"), d.get("height"))
P().feed(open(sys.argv[1], encoding="utf-8").read())' "$LOG.frame"
}
no_frame_left() { # <label>
  local left
  left=$(find "$NTMP" -name 'visual-capture-frame.*')
  [ -z "$left" ] && pass "$1: 감싸는 HTML 이 남지 않는다" || fail "$1: 감싸는 HTML 이 남았다: ${left}"
}
opened() { sed -nE 's/^arg=((file|http):.*)$/\1/p' "$LOG"; }

screen_url=$(file_url "$T/site/screen.html")
ncap ok ref "$T/site/screen.html" --out "$T/out" --size 499x700
[ "$RC" = 0 ] && [ "$(cat "$T/cap.out")" = "찍음 $T/out/ref.png" ] && pass "narrow ref: 출력 문면은 넓은 폭과 같다" || fail "narrow ref = ${RC} $(cat "$T/cap.out")"
[ "$(frame)" = "${screen_url} 499 700" ] && pass "narrow ref: iframe 하나가 원래 주소를 요청한 폭과 높이로 연다" || fail "narrow ref iframe = $(frame)"
# Without it the real Chrome leaves the image's bottom white in some runs only,
# so the real narrow render below cannot be relied on to catch its loss.
grep -qE 'iframe \{[^}]*will-change: transform' "$LOG.frame" && pass "narrow ref: iframe 을 뷰포트 밖까지 미리 그리게 한다" || fail "narrow ref: 감싸는 HTML 의 iframe 에 will-change:transform 이 없다"
grep -qxF 'arg=--window-size=499,700' "$LOG" && pass "narrow ref: --window-size 는 요청한 크기 그대로" || fail "narrow ref --window-size = $(grep -- '--window-size' "$LOG")"
no_frame_left "narrow ref"

ncap ok app --root "$T/site" --out "$T/out" --size 499x700 --timeout 20
port=$(sed -nE 's/^서버 127\.0\.0\.1:([0-9]+)$/\1/p' "$T/cap.out")
[ "$RC" = 0 ] && [ -n "$port" ] && [ "$(frame)" = "http://127.0.0.1:${port}/index.html 499 700" ] \
  && pass "narrow app: iframe 하나가 루프백 주소를 요청한 폭과 높이로 연다" || fail "narrow app = ${RC} $(cat "$T/cap.out") iframe = $(frame)"
no_frame_left "narrow app"

ncap hang ref "$T/site/screen.html" --out "$T/out" --size 499x700 --timeout 1
[ "$RC" = 1 ] && [ "$(frame)" = "${screen_url} 499 700" ] && pass "narrow timeout: 감싸는 HTML 을 연 채 제한 시간에 멈춘다" || fail "narrow timeout = ${RC} iframe = $(frame)"
no_frame_left "narrow timeout"

ncap ok ref "$T/site/screen.html" --out "$T/out" --size 500x700
[ "$RC" = 0 ] && [ "$(opened)" = "$screen_url" ] && pass "폭 500 ref: 원래 주소를 바로 연다" || fail "폭 500 ref = ${RC} URL = $(opened)"
ncap ok app --root "$T/site" --out "$T/out" --size 500x700 --timeout 20
port=$(sed -nE 's/^서버 127\.0\.0\.1:([0-9]+)$/\1/p' "$T/cap.out")
[ "$RC" = 0 ] && [ -n "$port" ] && [ "$(opened)" = "http://127.0.0.1:${port}/index.html" ] && pass "폭 500 app: 원래 주소를 바로 연다" || fail "폭 500 app = ${RC} URL = $(opened)"
# --- url ----------------------------------------------------------------------
# The browser is always the fake one: no case here reaches outside. A run's
# CC_PIPELINE_RUN_ID may be inherited, so the cases that expect a capture drop it.
inherited_run=${CC_PIPELINE_RUN_ID-}
unset CC_PIPELINE_RUN_ID
addr='https://example.com/a/b?x=1&y=%ED%95%9C#top'
rm -f "$T/out/url.png"
cap ok url "$addr" --out "$T/out" --size 1200x700
[ "$RC" = 0 ] && grep -qxF "찍음 $T/out/url.png" "$T/cap.out" && [ -s "$T/out/url.png" ] && pass "url: 찍고 경로를 알린다" || fail "url = ${RC} $(cat "$T/cap.out")"
grep -qxF "arg=$addr" "$LOG" && pass "url: 폭 500 이상은 주소를 그대로 연다" || fail "url 주소 = $(tail -n 1 "$LOG")"
grep -qxF 'arg=--window-size=1200,700' "$LOG" && pass "url: --window-size 는 --size 를 따른다" || fail "url 의 --window-size = $(grep -- '--window-size' "$LOG")"
if grep -q '^arg=--proxy' "$LOG"; then
  fail "url: argv 에 프록시 플래그가 있다 — $(grep '^arg=--proxy' "$LOG")"
else
  pass "url: argv 에 프록시 플래그가 없다"
fi

# refused <case> <phrase> <address> — a usage error that never starts the
# browser and never repeats the address
refused() {
  cap ok url "$3" --out "$T/out"
  if [ "$RC" = 2 ] && grep -qF "$2" "$T/cap.out" && [ ! -s "$LOG" ] && ! grep -qF "${3%%$'\n'*}" "$T/cap.out"; then
    pass "url 거절: $1"
  else
    fail "url 거절: $1 = ${RC} $(cat "$T/cap.out")"
  fi
}
refused "file 스킴" 'http:// 나 https:// 로 시작해야 한다' "file://$T/site/screen.html"
refused "스킴 없음" 'http:// 나 https:// 로 시작해야 한다' 'example.com/a'
refused "사용자 정보" '사용자 정보(@)가 든 주소' 'https://user:pw@example.com/a'
refused "호스트 없음" '호스트가 없다' 'https:///user:pw@example.com/a'
refused "공백" '쓸 수 없는 문자' 'https://example.com/a b'
refused "큰따옴표" '쓸 수 없는 문자' 'https://example.com/a"b'
refused "작은따옴표" '쓸 수 없는 문자' "https://example.com/a'b"
refused "꺾쇠" '쓸 수 없는 문자' 'https://example.com/<b>'
refused "역슬래시" '쓸 수 없는 문자' 'https://example.com\a'
refused "끝의 줄바꿈" '쓸 수 없는 문자' 'https://example.com/a
'
cap ok url 'https://example.com/@name' --out "$T/out"
[ "$RC" = 0 ] && pass "url: 경로의 @ 는 사용자 정보가 아니다" || fail "url 경로의 @ = ${RC} $(cat "$T/cap.out")"
export CC_PIPELINE_RUN_ID=20260101-00000000
refused "런 안" '런 안에서는 외부 주소를 찍지 않는다' 'https://example.com/a'
unset CC_PIPELINE_RUN_ID
[ -z "$inherited_run" ] || export CC_PIPELINE_RUN_ID="$inherited_run"

# --- narrow frame -------------------------------------------------------------
# Under a width of 500 the browser opens a temporary page with one iframe of the
# requested size; the fake keeps a copy, because the helper deletes the page.
# A PORT in the expected src stands for the port `app` reports.
narrow() { # <label> <expected src> <args...>
  local label=$1 src=$2 page
  shift 2
  rm -f "$T/frame.copy"
  export FAKE_CHROME_COPY="$T/frame.copy"
  RC=0
  : > "$LOG"
  env -u CC_PIPELINE_RUN_ID PATH="$T/stub:$PATH" FAKE_CHROME_LOG="$LOG" FAKE_CHROME_MODE=copy \
    bash "$CAPTURE" "$@" > "$T/cap.out" 2>&1 || RC=$?
  unset FAKE_CHROME_COPY
  src=${src/PORT/$(sed -nE 's/^서버 127\.0\.0\.1:([0-9]+)$/\1/p' "$T/cap.out")}
  page=$(sed -nE 's/^arg=(file:.*frame\.html)$/\1/p' "$LOG")
  [ "$RC" = 0 ] && [ -n "$page" ] && pass "${label}: 폭 500 미만은 임시 페이지를 연다" || fail "${label} = ${RC} $(cat "$T/cap.out") $(tail -n 1 "$LOG")"
  grep -qxF "<iframe src=\"${src}\" width=\"390\" height=\"844\"></iframe>" "$T/frame.copy" 2>/dev/null \
    && pass "${label}: 요청한 크기의 iframe 하나가 대상을 담는다" || fail "${label} 임시 페이지 = $(cat "$T/frame.copy" 2>/dev/null || echo 없음)"
  grep -qxF 'arg=--window-size=390,844' "$LOG" && pass "${label}: 창 크기도 요청한 크기" || fail "${label} 창 크기 = $(grep -- '--window-size' "$LOG")"
  [ -n "$page" ] && [ ! -e "${page#file://}" ] && pass "${label}: 임시 페이지는 끝나면 지운다" || fail "${label}: 임시 페이지가 남았다 ${page}"
}
narrow "url 390" 'https://example.com/a/b?x=1&amp;y=%ED%95%9C#top' url "$addr" --out "$T/out" --size 390x844
if grep -q '^arg=--proxy' "$LOG"; then fail "url 390: 프록시 플래그가 있다"; else pass "url 390: 프록시 플래그가 없다"; fi
narrow "ref 390" "$(file_url "$T/site/screen.html")" ref "$T/site/screen.html" --out "$T/out" --size 390x844
grep -qxF 'arg=--proxy-server=127.0.0.1:9' "$LOG" && pass "ref 390: 닫힌 프록시를 유지한다" || fail "ref 390: 닫힌 프록시가 없다"
narrow "app 390" 'http://127.0.0.1:PORT/index.html' app --root "$T/site" --out "$T/out" --size 390x844
grep -qxF 'arg=--proxy-server=127.0.0.1:9' "$LOG" && pass "app 390: 닫힌 프록시를 유지한다" || fail "app 390: 닫힌 프록시가 없다"
cap ok ref "$T/site/screen.html" --out "$T/out" --size 500x844
grep -qxF "arg=$(file_url "$T/site/screen.html")" "$LOG" && pass "ref 500: 화면 파일을 바로 연다" || fail "ref 500 URL = $(tail -n 1 "$LOG")"
cap ok app --root "$T/site" --out "$T/out" --size 500x844
port=$(sed -nE 's/^서버 127\.0\.0\.1:([0-9]+)$/\1/p' "$T/cap.out")
grep -qxF "arg=http://127.0.0.1:${port}/index.html" "$LOG" && pass "app 500: index.html 을 바로 연다" || fail "app 500 URL = $(tail -n 1 "$LOG")"

# --- no index -----------------------------------------------------------------
mkdir -p "$T/empty"
cap ok app --root "$T/empty" --out "$T/out"
[ "$RC" = 1 ] && grep -qxF '비교 안 함 — --root 에 index.html 이 없다' "$T/cap.out" && pass "app: index.html 이 없으면 비교 안 함" || fail "app index 없음 = ${RC} $(cat "$T/cap.out")"

# --- no Chrome ----------------------------------------------------------------
mkdir -p "$T/bare" "$T/nochrome"
for tool in bash env dirname basename git grep tr sed head mktemp rm pkill sleep cat; do
  p=$(command -v "$tool" || true)
  [ -n "$p" ] && ln -s "$p" "$T/bare/$tool"
done
sed "s|^readonly MAC_CHROME=.*|readonly MAC_CHROME='$T/nochrome/Google Chrome'|" "$CAPTURE" > "$T/capture-nomac.sh"
RC=0
env PATH="$T/bare" "$T/bare/bash" "$T/capture-nomac.sh" ref "$T/site/screen.html" --out "$T/out" > "$T/cap.out" 2>&1 || RC=$?
[ "$RC" = 1 ] && grep -qxF '비교 안 함 — Chrome 없음' "$T/cap.out" && pass "PATH 에도 macOS 경로에도 없으면 비교 안 함 — Chrome 없음" || fail "Chrome 없음 = ${RC} $(cat "$T/cap.out")"

# --- real render --------------------------------------------------------------
# The real browser, found the way the helper finds it: no stub on PATH. The
# screen with the token block must paint its background with the tokens file's
# --color-bg (#123456 in the light theme); without the block the variable is
# empty and the page stays white.
cat > "$T/pixel.py" <<'PY'
import struct, sys, zlib
path, x, y = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
data = open(path, 'rb').read()
if data[:8] != b'\x89PNG\r\n\x1a\n':
    sys.exit('PNG 가 아니다')
pos, idat = 8, b''
w = h = depth = ctype = inter = None
while pos < len(data):
    n, kind = struct.unpack('>I4s', data[pos:pos + 8])
    body = data[pos + 8:pos + 8 + n]
    pos += 12 + n
    if kind == b'IHDR':
        w, h, depth, ctype, _, _, inter = struct.unpack('>IIBBBBB', body)
    elif kind == b'IDAT':
        idat += body
    elif kind == b'IEND':
        break
if depth != 8 or ctype not in (2, 6) or inter != 0:
    sys.exit('읽지 못하는 PNG 형식 (깊이 %s, 색 형식 %s, 비월 %s)' % (depth, ctype, inter))
if not (0 <= x < w and 0 <= y < h):
    sys.exit('좌표가 그림 밖이다 (%dx%d)' % (w, h))
bpp = 3 if ctype == 2 else 4
raw = zlib.decompress(idat)
stride = w * bpp
prev = bytearray(stride)
i = 0
for _ in range(y + 1):
    f = raw[i]
    line = bytearray(raw[i + 1:i + 1 + stride])
    i += 1 + stride
    for k in range(stride):
        a = line[k - bpp] if k >= bpp else 0
        b = prev[k]
        c = prev[k - bpp] if k >= bpp else 0
        if f == 1:
            line[k] = (line[k] + a) & 255
        elif f == 2:
            line[k] = (line[k] + b) & 255
        elif f == 3:
            line[k] = (line[k] + (a + b) // 2) & 255
        elif f == 4:
            p = a + b - c
            pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
            line[k] = (line[k] + (a if pa <= pb and pa <= pc else (b if pb <= pc else c))) & 255
    prev = line
print('#%02x%02x%02x' % tuple(prev[x * bpp:x * bpp + 3]))
PY
mkdir -p "$T/real" "$T/real-out"
real_screen() { # <out> <with|without>
  {
    echo '<!doctype html>'
    echo '<html><head>'
    if [ "$2" = with ]; then echo '<style data-cc-tokens>'; cat "$TOKENS"; echo '</style>'; fi
    echo '<style>'
    echo 'html, body { margin: 0; height: 100%; background: var(--color-bg); }'
    echo '</style>'
    echo '</head><body></body></html>'
  } > "$1"
}
real_screen "$T/real/with.html" with
real_screen "$T/real/without.html" without
rc=0; bash "$CHECK" scan "$T/real/with.html" --tokens "$TOKENS" > "$T/real/scan.out" 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "실제 렌더 화면은 visual-check.sh scan --tokens 에서 발견 0" || fail "실제 렌더 화면 scan --tokens = ${rc}: $(grep -vE '^# ' "$T/real/scan.out" | head -n 3)"
# real_pixel <screen> <png name> [size] — capture with the real browser and set
# PX to the pixel at (200,150) of a 400x300 viewport (or of the given size), or
# to the failure; a directory in place of the screen is captured with `app`. The
# suite ends with exit 2 when the helper finds no Chrome.
real_pixel() {
  local rc=0 sub=ref
  local -a target
  target=("$1")
  if [ -d "$1" ]; then sub=app; target=(--root "$1"); fi
  bash "$CAPTURE" "$sub" "${target[@]}" --out "$T/real-out" --size "${3:-400x300}" --timeout 60 > "$T/real/cap.out" 2>&1 || rc=$?
  if grep -qxF '비교 안 함 — Chrome 없음' "$T/real/cap.out"; then
    echo "test-visual-capture: 실제 Chrome 이 없다 — real render 사례는 건너뛰지 않는다" >&2
    exit 2
  fi
  if [ "$rc" != 0 ]; then
    PX="캡처 실패 ${rc}: $(cat "$T/real/cap.out")"
    return 0
  fi
  mv "$T/real-out/$sub.png" "$T/real-out/$2"
  PX=$(python3 -I "$T/pixel.py" "$T/real-out/$2" 200 150 2>&1 || true)
}
real_pixel "$T/real/with.html" with.png
[ "$PX" = '#123456' ] && pass "real render: 토큰 블록을 담은 화면은 배경 토큰 색 (#123456)" || fail "real render: 블록 있는 화면 화소 = ${PX} (기대 #123456)"
real_pixel "$T/real/without.html" without.png
[ "$PX" = '#ffffff' ] && pass "real render: 토큰 블록을 뺀 화면은 흰색 (#ffffff)" || fail "real render: 블록 없는 화면 화소 = ${PX} (기대 #ffffff)"
printf '%s\n' '<!doctype html><style>@media (width: 390px) { body { background: #00ff00; } }</style><body></body>' > "$T/real/narrow.html"
real_pixel "$T/real/narrow.html" narrow.png 390x300
[ "$PX" = '#00ff00' ] && pass "real render: 폭 390 은 390 으로 배치된다" || fail "real render: 폭 390 화면 화소 = ${PX} (기대 #00ff00)"
mkdir -p "$T/real/app"
cp "$T/real/narrow.html" "$T/real/app/index.html"
real_pixel "$T/real/app" narrow-app.png 390x300
[ "$PX" = '#00ff00' ] && pass "real render: app 도 폭 390 은 390 으로 배치된다" || fail "real render: app 폭 390 화면 화소 = ${PX} (기대 #00ff00)"

# --- real narrow render -------------------------------------------------------
# Chrome lays a window narrower than 500 out at 500 and crops the image, so a
# page captured that way loses its right edge and reads the wrong media query.
# The page is taller than every capture: a scrollbar would move the right edge.
mkdir -p "$T/narrow"
cat > "$T/narrow/index.html" <<'HTML'
<!doctype html><meta charset="utf-8"><style>
html, body { margin: 0; }
body { position: relative; height: 3000px; }
#edge { position: absolute; top: 0; right: 0; width: 20px; height: 40px; background: #ff0000; }
#band { position: absolute; top: 50px; left: 0; width: 100px; height: 40px; background: #00ff00; }
@media (max-width: 450px) { #band { background: #ff00ff; } }
#foot { position: fixed; bottom: 0; left: 0; width: 100px; height: 20px; background: #0000ff; }
</style><div id="edge"></div><div id="band"></div><div id="foot"></div>
HTML
# narrow_pixels <label> <x of the last column> <y of the last row> <band colour> <capture args...>
narrow_pixels() {
  local label=$1 last=$2 bottom=$3 band=$4 png rc=0 got
  shift 4
  png="$T/real-out/$1.png"
  rm -f "$png"
  bash "$CAPTURE" "$@" --out "$T/real-out" --timeout 60 > "$T/real/cap.out" 2>&1 || rc=$?
  if [ "$rc" != 0 ]; then
    fail "${label}: 캡처 실패 ${rc}: $(cat "$T/real/cap.out")"
    return 0
  fi
  got=$(python3 -I "$T/pixel.py" "$png" "$last" 10 2>&1 || true)
  [ "$got" = '#ff0000' ] && pass "${label}: 오른쪽 끝 요소가 이미지의 오른쪽 끝에 있다" || fail "${label}: 오른쪽 끝 화소 = ${got} (기대 #ff0000)"
  got=$(python3 -I "$T/pixel.py" "$png" 0 60 2>&1 || true)
  [ "$got" = "$band" ] && pass "${label}: 미디어 쿼리가 요청한 폭으로 갈린다 (${band})" || fail "${label}: 띠 화소 = ${got} (기대 ${band})"
  got=$(python3 -I "$T/pixel.py" "$png" 0 "$bottom" 2>&1 || true)
  [ "$got" = '#0000ff' ] && pass "${label}: 아래에 고정한 요소가 이미지의 마지막 행에 있다" || fail "${label}: 마지막 행 화소 = ${got} (기대 #0000ff)"
}
narrow_pixels "real narrow ref 390x900" 389 899 '#ff00ff' ref "$T/narrow/index.html" --size 390x900
narrow_pixels "real narrow ref 390x2400" 389 2399 '#ff00ff' ref "$T/narrow/index.html" --size 390x2400
narrow_pixels "real narrow app 390x900" 389 899 '#ff00ff' app --root "$T/narrow" --size 390x900
narrow_pixels "real ref 500x900" 499 899 '#00ff00' ref "$T/narrow/index.html" --size 500x900

# --- font render --------------------------------------------------------------
# A carried font. The fixture is a woff2 whose only letter, `가`, is a square
# that fills the whole em. The subsetting tools fail here, so the repository
# font is carried as it is; the placed screen must pass the scan, and at 300px
# the letter must paint every pixel looked at. The same screen without the font
# draws a device font's strokes, which leave some of them unpainted.
FONTS="$repo_root/plugins/cc-cmds/orchestrator/visual-fonts.py"
mkdir -p "$T/font/repo/fonts" "$T/font/ds" "$T/font/bin"
python3 -c 'import base64,sys; open(sys.argv[1],"wb").write(base64.b64decode(sys.argv[2]))' "$T/font/repo/fonts/square.woff2" \
  'd09GMgABAAAAAAEEAAoAAAAAAkgAAAC9AAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAABmAANAocNgE2AiQDBgsGAAQgBT4HIBunAQAeh3GssA2tpH8UD//dm/fNm03rXJpYaWDFSykWgRD8E+EFDdiAhDdzOoEL518nxxe64MHgqmdOAs7aAspjrByOUjxfZbb40VOJAXbW0Onk8gC5rA8AWAYFiQUpsKBaRlUFnUFfPg4BoICKQEUPUAFRDc8O9VtrQCD4+zV/Mr35P5LZ4HujsTKQLZeRCggf3IAGMBfZQKCoAhQAABSLUtRRYY7eL6bMOXBg2ZE3X868u3Loyo0vj1ueAgA='
printf '%s\n' '#!/bin/sh' 'exit 1' > "$T/font/bin/pyftsubset"
chmod +x "$T/font/bin/pyftsubset"
mkdir -p "$T/font/py/fontTools"
echo 'raise SystemExit(1)' > "$T/font/py/fontTools/__init__.py"
printf '%s\n' ':root { --font-title: "CC Square", sans-serif; --color-ink: #123456; }' > "$T/font/ds/tokens.css"
echo '- CC Square | 기타 | 400 | 보통 | 레포:fonts/square.woff2 | 저자 선택: 네모 글자' > "$T/font/ds/fonts.md"
font_screen() { # <out> <tokens.css>
  {
    echo '<!doctype html>'
    echo '<html><head>'
    echo '<style data-cc-tokens>'; cat "$2"; echo '</style>'
    echo '<style>'
    echo 'html, body { margin: 0; }'
    echo 'p { margin: 0; font: 400 300px/300px var(--font-title); color: var(--color-ink); }'
    echo '</style>'
    echo '</head><body><p>가</p></body></html>'
  } > "$1"
}
font_screen "$T/font/plain.html" "$T/font/ds/tokens.css"
rc=0; env PATH="$T/font/bin:$PATH" PYTHONPATH="$T/font/py" python3 "$FONTS" fetch "$T/font/ds" --repo "$T/font/repo" > "$T/font/fetch.out" 2>&1 || rc=$?
grep -qF '원본 그대로' "$T/font/ds/fonts.json" && [ "$rc" = 0 ] && pass "글꼴 렌더: 줄이는 도구가 없으면 레포 woff2 를 원본 그대로 싣는다" || fail "글꼴 렌더: fetch = ${rc} $(cat "$T/font/fetch.out" "$T/font/ds/fonts.json")"
font_screen "$T/font/square.html" "$T/font/ds/tokens.css"
rc=0; python3 "$FONTS" place "$T/font/square.html" "$T/font/ds" > "$T/font/place.out" 2>&1 || rc=$?
[ "$rc" = 0 ] && grep -qF 'data:font/woff2;base64,' "$T/font/square.html" && pass "글꼴 렌더: place 가 글꼴 블록을 넣는다" || fail "글꼴 렌더: place = ${rc} $(cat "$T/font/place.out")"
rc=0; bash "$CHECK" scan "$T/font/square.html" --tokens "$T/font/ds/tokens.css" > "$T/font/scan.out" 2>&1 || rc=$?
[ "$rc" = 0 ] && pass "글꼴 렌더: place 한 화면은 scan --tokens 에서 발견 0" || fail "글꼴 렌더: scan = ${rc} $(grep -vE '^# ' "$T/font/scan.out" | cut -c1-200 | head -n 3)"
# ink_count <screen> <png name> — how many of the pixels looked at are the ink
# colour, `<n>/<all>`, or the capture failure.
ink_count() {
  local xy n=0 all=0
  real_pixel "$1" "$2"
  case "$PX" in '#'*) ;; *) INK=$PX; return 0 ;; esac
  for xy in '10 10' '150 10' '290 10' '10 150' '80 80' '150 150' '220 220' '290 150' '10 290' '150 290' '290 290'; do
    all=$((all + 1))
    # shellcheck disable=SC2086
    [ "$(python3 -I "$T/pixel.py" "$T/real-out/$2" $xy 2>&1 || true)" != '#123456' ] || n=$((n + 1))
  done
  INK="$n/$all"
}
ink_count "$T/font/square.html" square.png
[ "$INK" = 11/11 ] && pass "글꼴 렌더: 실은 글꼴의 네모 글자가 화소를 모두 채운다" || fail "글꼴 렌더: 글자 색 화소 = ${INK} (기대 11/11)"
ink_count "$T/font/plain.html" plain.png
case "$INK" in
  11/11) fail "글꼴 렌더: 글꼴 없는 화면도 화소를 모두 채웠다" ;;
  */11) pass "글꼴 렌더: 글꼴 없는 대조 화면은 채우지 않는다 (${INK})" ;;
  *) fail "글꼴 렌더: 대조 화면 = ${INK}" ;;
esac

echo
echo "passed=${passed} failures=${failures}"
[ "$failures" = 0 ] || exit 1
