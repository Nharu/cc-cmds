#!/usr/bin/env bash
# Executable specification of plugins/cc-cmds/orchestrator/visual-motion.py.
#
# Cases:
#   check     one clean screen per form, then one change per case that must be
#             found: motion-spec, motion-reduced, motion-token, motion-code; a
#             screen without a block has no finding unless --require is given
#   system    the pair of token file and token document, with and without
#             motion tokens
#   table     the Markdown table, the reasons for no motion, no block
#   lookup    the Chrome names, the macOS path and the isolation arguments are
#             those of visual-capture.sh
#   fake      `frames` and `compare` against a fake browser that answers over
#             the debugging pipe: 일치, 어긋남, 확인 못함, scene names, input or
#             attribute, the runtime, the map
#   usage     exit 2 and the declared downgrades (exit 1)
#   real      with a Chrome on this host, the same screens are really played;
#             without one the suite prints that it skipped them
#
# Usage:
#   bash scripts/test-visual-motion.sh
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
MOTION="$repo_root/plugins/cc-cmds/orchestrator/visual-motion.py"
CAPTURE="$repo_root/plugins/cc-cmds/orchestrator/visual-capture.sh"

[[ -x "$MOTION" ]] || { echo "test-visual-motion: missing or not executable: $MOTION" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "test-visual-motion: python3 이 없다" >&2; exit 2; }

passed=0
failures=0
pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }
check() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1 — 얻음 [$2] 기대 [$3]"; fi; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-visual-motion.XXXXXX")
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
TAB=$(printf '\t')

cat > "$WORK/tokens.css" <<'EOF'
:root {
  --color-bg: #ffffff;
  --color-accent: #0055ff;
  --duration-fast: 120ms;
  --duration-enter: 200ms;
  --duration-page: 320ms;
  --duration-turn: 800ms;
  --easing-enter: cubic-bezier(0.2, 0, 0, 1);
  --easing-linear: linear;
}
EOF
cat > "$WORK/plain.css" <<'EOF'
:root { --color-bg: #ffffff; --color-accent: #0055ff; }
EOF

# --- fixtures -------------------------------------------------------------------
# A DC screen with a click panel, its exit, a transition to another screen, a
# progress ring and a scroll-linked bar; `@TOKENS@` is the token block.
cat > "$WORK/dc.src" <<'EOF'
<!doctype html>
<html lang="ko"><head><meta charset="utf-8">
<script src="./support.js"></script>
<style data-cc-tokens>
@TOKENS@
</style>
<script type="application/json" data-cc-motion>
{"v": 1,
 "items": [
  {"id": "panel-open", "kind": "등장", "element": "필터 패널",
   "trigger": {"on": "click", "by": "필터 버튼"},
   "frames": [{"at": 0, "opacity": 0, "translateY": "8px"}, {"at": 100, "opacity": 1, "translateY": "0px"}],
   "duration": "duration-enter", "easing": "easing-enter", "delay": "0ms", "repeat": 1, "direction": "normal",
   "reduced": {"do": "짧은 페이드", "duration": "duration-fast"}, "why": "버튼에서 나왔다는 관계를 보인다"},
  {"id": "panel-close", "kind": "퇴장", "element": "필터 패널",
   "trigger": {"on": "click", "by": "필터 버튼", "after": "panel-open"},
   "frames": [{"at": 0, "opacity": 1, "translateY": "0px"}, {"at": 100, "opacity": 0, "translateY": "8px"}],
   "duration": "duration-enter", "easing": "easing-enter",
   "reduced": {"do": "짧은 페이드", "duration": "duration-fast"}, "why": "닫힌 곳을 알린다"},
  {"id": "to-detail", "kind": "화면 전환", "element": "상세 화면", "to_screen": "detail",
   "trigger": {"on": "navigate", "by": "상세 버튼"},
   "frames": [{"at": 0, "translateX": "100%"}, {"at": 100, "translateX": "0px"}],
   "duration": "duration-page", "easing": "easing-enter",
   "reduced": {"do": "즉시"}, "why": "앞으로 들어간다는 방향을 보인다"},
  {"id": "ring", "kind": "진행 표시", "element": "저장 표시",
   "trigger": {"on": "loop"},
   "frames": [{"at": 0, "rotate": "0deg"}, {"at": 100, "rotate": "360deg"}],
   "duration": "duration-turn", "easing": "easing-linear", "repeat": "infinite",
   "reduced": {"do": "없앰"}, "why": "일하는 중임을 알린다"},
  {"id": "read", "kind": "스크롤 연동", "element": "읽은 양",
   "trigger": {"on": "scroll"}, "scroll": {"axis": "block", "from": "0%", "to": "100%"},
   "frames": [{"at": 0, "scaleX": 0}, {"at": 100, "scaleX": 1}],
   "reduced": {"do": "없앰"}, "why": "남은 길이를 보인다"}
 ],
 "none": [{"where": "표의 행", "why": "행이 많아 읽기를 방해한다"}]}
</script>
<style>
body { margin: 0; background: var(--color-bg); }
.btn { width: 60px; height: 44px; }
.panel { height: 50px; background: var(--color-accent); opacity: 0; transform: translateY(8px); transition: opacity var(--duration-enter) var(--easing-enter), transform var(--duration-enter) var(--easing-enter); }
.root[data-state="open"] .panel { opacity: 1; transform: none; }
.dest { position: fixed; inset: 0; visibility: hidden; transform: translateX(100%); transition: transform var(--duration-page) var(--easing-enter); }
.root[data-page="detail"] .dest { visibility: visible; transform: none; }
@keyframes turn { from { transform: rotate(0deg); } to { transform: rotate(360deg); } }
.ring { width: 20px; height: 20px; animation: turn var(--duration-turn) var(--easing-linear) infinite; }
@keyframes grow { from { transform: scaleX(0); } to { transform: scaleX(1); } }
.box { height: 100px; overflow: auto; scroll-timeline: --read block; }
.bar { position: sticky; top: 0; height: 6px; background: var(--color-accent); animation: grow linear both; animation-timeline: --read; }
.long { height: 300px; }
@media (prefers-reduced-motion: reduce) {
  .panel { transform: none; transition: opacity var(--duration-fast) linear; }
  .dest { transition: none; }
  .ring { animation: none; }
  .bar { animation: none; }
}
</style></head><body>
<x-dc><div class="root" data-state="{{view}}" data-page="{{page}}">
<button class="btn" onClick="{{toggle}}" data-motion-trigger="panel-open panel-close">필터</button>
<button class="btn" onClick="{{go}}" data-motion-trigger="to-detail">상세</button>
<div class="panel" data-motion="panel-open panel-close">패널</div>
<div class="ring" data-motion="ring"></div>
<div class="box"><div class="bar" data-motion="read"></div><div class="long"></div></div>
<div class="dest" data-motion="to-detail" data-cc-transition-to="detail">상세 화면</div>
</div></x-dc>
<script type="text/x-dc" data-dc-script>
class Component extends DCLogic {
  state = { open: false, page: "list" };
  renderVals() {
    return {
      view: this.state.open ? "open" : "closed",
      page: this.state.page,
      toggle: () => this.setState({ open: !this.state.open }),
      go: () => this.setState({ page: "detail" }),
    };
  }
}
</script></body></html>
EOF

# A plain screen: a hover colour, and a click panel started by writing `set`.
cat > "$WORK/plain.src" <<'EOF'
<!doctype html>
<html lang="ko"><head><meta charset="utf-8">
<style data-cc-tokens>
@TOKENS@
</style>
<script type="application/json" data-cc-motion>
{"v": 1,
 "items": [
  {"id": "button-hover", "kind": "상태 변화", "element": "저장 버튼",
   "trigger": {"on": "hover"},
   "frames": [{"at": 0, "background": "color-bg"}, {"at": 100, "background": "color-accent"}],
   "duration": "duration-fast", "easing": "easing-linear",
   "reduced": {"do": "유지"}, "why": "누를 수 있음을 알린다"},
  {"id": "sheet-open", "kind": "등장", "element": "시트",
   "trigger": {"on": "click", "by": "저장 버튼", "set": {"target": ".sheet", "attr": "data-state", "value": "open"}},
   "frames": [{"at": 0, "opacity": 0}, {"at": 100, "opacity": 1}],
   "duration": "duration-enter", "easing": "easing-enter",
   "reduced": {"do": "즉시"}, "why": "새로 열린 것을 알린다"}
 ]}
</script>
<style>
body { margin: 0; }
.save { width: 80px; height: 44px; background: var(--color-bg); transition: background-color var(--duration-fast) var(--easing-linear); }
.save:hover { background: var(--color-accent); }
.sheet { height: 80px; opacity: 0; transition: opacity var(--duration-enter) var(--easing-enter); }
.sheet[data-state="open"] { opacity: 1; }
@media (prefers-reduced-motion: reduce) { .sheet { transition: none; } }
</style></head><body>
<button class="save" data-motion="button-hover" data-motion-trigger="button-hover sheet-open">저장</button>
<div class="sheet" data-state="closed" data-motion="sheet-open">시트</div>
</body></html>
EOF

# fill <source> <token file> <out>
fill() {
  python3 -I -c 'import sys
s, t, o = sys.argv[1:]
r = lambda p: open(p, encoding="utf-8").read()
open(o, "w", encoding="utf-8").write(r(s).replace("@TOKENS@\n", r(t)))' "$1" "$2" "$3"
}
mkdir -p "$WORK/s"
DC="$WORK/s/doc.home.html"
PLAIN="$WORK/s/doc.edit.html"
fill "$WORK/dc.src" "$WORK/tokens.css" "$DC"
fill "$WORK/plain.src" "$WORK/tokens.css" "$PLAIN"
printf '%s\n' '<!doctype html><html><head><style>.a { transition: opacity 1s; }</style></head><body onclick="go()"><p class="a">{{x}}</p></body></html>' > "$WORK/s/doc.old.html"

# mutate <base> <out> <old> <new> — every occurrence; the old text must exist
mutate() {
  python3 -I -c 'import sys
b, o, old, new = sys.argv[1:]
s = open(b, encoding="utf-8").read()
sys.exit("없는 문면: " + old) if old not in s else open(o, "w", encoding="utf-8").write(s.replace(old, new))' "$1" "$2" "$3" "$4"
}
run() { rc=0; "$MOTION" "$@" > "$WORK/out.txt" 2> "$WORK/err.txt" || rc=$?; }
rules() { sed -nE 's/^(motion-[a-z]+) .*/\1/p' "$WORK/out.txt" | sort -u | tr '\n' ' ' | sed 's/ $//'; }

# --- check ----------------------------------------------------------------------
run check "$DC" "$PLAIN" --tokens "$WORK/tokens.css" --require
check "check: 온전한 DC 화면과 일반 화면은 발견 0" "$rc $(cat "$WORK/out.txt" "$WORK/err.txt")" "0 "
run check "$WORK/s/doc.old.html" --tokens "$WORK/tokens.css"
check "check: 블록 없는 화면은 발견이 없다" "$rc $(cat "$WORK/out.txt")" "0 "
run check "$WORK/s/doc.old.html" --tokens "$WORK/tokens.css" --require
check "check: --require 면 블록 없음이 줄 1 의 motion-spec 한 건" "$rc $(cat "$WORK/out.txt")" "1 motion-spec $WORK/s/doc.old.html:1 모션 명세 블록이 없음"

# found <base> <rule id> <phrase of the finding> <old> <new> — only that rule
found() {
  mutate "$1" "$WORK/m.html" "$4" "$5"
  run check "$WORK/m.html" --tokens "${CSS:-$WORK/tokens.css}"
  if [[ "$rc" == 1 && "$(rules)" == "$2" ]] && grep -qE "^$2 $WORK/m\.html:[0-9]+ " "$WORK/out.txt" && grep -qF -- "$3" "$WORK/out.txt"; then
    pass "check: $2 — $3"
  else
    fail "check: $2 — $3 = ${rc} $(cat "$WORK/out.txt" "$WORK/err.txt")"
  fi
}
# clean <label> <base> <old> <new>
clean() {
  mutate "$2" "$WORK/m.html" "$3" "$4"
  run check "$WORK/m.html" --tokens "${CSS:-$WORK/tokens.css}"
  check "check: 발견 없음 — $1" "$rc $(cat "$WORK/out.txt" "$WORK/err.txt")" "0 "
}
found "$DC" motion-spec 'JSON 으로 읽히지 않음' '"v": 1,' '"v": 1'
found "$DC" motion-spec 'v 가 1 이 아님' '"v": 1,' '"v": 2,'
found "$DC" motion-spec '블록이 둘 이상' '</head>' '<script type="application/json" data-cc-motion>{}</script></head>'
found "$DC" motion-spec '화면 스타일 앞에 있지 않음' '<style data-cc-tokens>' '<style>.x { color: var(--color-bg); }</style><style data-cc-tokens>'
found "$DC" motion-spec 'kind 가 정한 값이 아님' '"kind": "퇴장"' '"kind": "나감"'
found "$DC" motion-spec 'trigger.on 이 정한 값이 아님' '{"on": "loop"}' '{"on": "always"}'
found "$DC" motion-spec '모르는 키 ease' '"repeat": "infinite"' '"repeat": "infinite", "ease": 1'
found "$DC" motion-spec 'trigger.after 가' '"after": "panel-open"' '"after": "panel-gone"'
found "$DC" motion-spec 'DC 화면의 계기에 set 이 있음' '{"on": "loop"}' '{"on": "loop", "set": {"target": ".ring", "attr": "data-x", "value": "y"}}'
found "$DC" motion-spec '0 에서 100 까지 커지지 않음' '{"at": 100, "rotate"' '{"at": 90, "rotate"'
found "$DC" motion-spec '화면 전환에 to_screen 이 없음' ' "to_screen": "detail",' ''
found "$DC" motion-spec 'data-motion 표지가 붙은 요소가 없음' ' data-motion="ring"' ''
found "$DC" motion-spec 'data-motion-trigger 표지가 붙은 요소가 없음' ' data-motion-trigger="to-detail"' ''
found "$DC" motion-spec '가 명세에 없음' 'data-motion="ring"' 'data-motion="ring ghost"'
found "$DC" motion-spec '명세 없는 움직임 — .btn' '.btn { width: 60px;' '.btn { transition: color var(--duration-fast); width: 60px;'
found "$DC" motion-spec '명세 없는 움직임 — style 속성' '<div class="long">' '<div class="long" style="animation: turn var(--duration-turn)">'
found "$DC" motion-spec 'none 의 항목에 where 와 why' '"where": "표의 행", ' ''
found "$PLAIN" motion-spec '계기에 set 이 없음' ', "set": {"target": ".sheet", "attr": "data-state", "value": "open"}' ''
found "$PLAIN" motion-spec '{target, attr' '"attr": "data-state"' '"attr": "class"'
found "$DC" motion-reduced '처분이 없거나' '"reduced": {"do": "즉시"}, ' ''
found "$DC" motion-reduced '회전에 유지를 씀' '"repeat": "infinite",
   "reduced": {"do": "없앰"}' '"repeat": "infinite",
   "reduced": {"do": "유지"}'
found "$DC" motion-reduced '큰 이동에 유지를 씀' '"do": "즉시"' '"do": "유지"'
found "$DC" motion-reduced '스크롤 연동에 유지를 씀' '"reduced": {"do": "없앰"}, "why": "남은' '"reduced": {"do": "유지"}, "why": "남은'
found "$PLAIN" motion-reduced '연출에 유지를 씀' '"kind": "상태 변화"' '"kind": "연출"'
found "$DC" motion-reduced '안에 이 요소의 스타일이 없음' '  .ring { animation: none; }
' ''
found "$DC" motion-token '토큰 이름 대신 값 320ms' '"duration": "duration-page"' '"duration": "320ms"'
found "$DC" motion-token '없는 토큰 이름' '"easing": "easing-linear"' '"easing": "easing-none"'
found "$DC" motion-token '값 200ms 로 적음' 'opacity var(--duration-enter)' 'opacity 200ms'
found "$PLAIN" motion-token 'background 의 #0055ff' '"background": "color-accent"' '"background": "#0055ff"'
found "$DC" motion-code '허용 목록 밖의 식별자 fetch' 'go: () => this.setState({ page: "detail" })' 'go: () => fetch("/x")'
found "$DC" motion-code '허용 목록 밖의 식별자 document' 'page: this.state.page' 'page: document.title'
found "$DC" motion-code '허용 목록 밖의 식별자 setTimeout' 'go: () => this.setState({ page: "detail" })' 'go: () => setTimeout(() => this.setState({ page: "detail" }), 10)'
found "$DC" motion-code '허용 목록 밖의 식별자 constructor' 'this.state.page,' 'this.state.constructor,'
found "$DC" motion-code '대괄호 멤버 접근' 'this.state.page,' 'this.state["page"],'
found "$DC" motion-code '템플릿 문자열의' 'this.state.page,' '`${this.state.page}`,'
found "$DC" motion-code 'state 의 초기값이 리터럴이 아님' 'open: false, page' 'open: this.open, page'
found "$DC" motion-code 'class 속성에 허용하지 않는 구멍' 'class="long"' 'class="{{view}}"'
found "$DC" motion-code '글자 자리의 구멍' '>패널<' '>{{view}}<'
found "$DC" motion-code '허용하지 않는 스크립트' '</body>' '<script>var a = 1;</script></body>'
found "$PLAIN" motion-code 'onclick 속성에 허용하지 않는 동작 코드' '<button class="save"' '<button onclick="go()" class="save"'

clean '화살표 함수의 매개변수' "$DC" 'go: () => this.setState({ page: "detail" })' 'go: (next) => this.setState({ page: next })'
clean '이름 둘을 단 계기' "$DC" '>필터<' '>거르기<'
clean '모션이 없고 none 에 이유가 있는 화면' "$DC" '<div class="long">' '<div class="long" data-long="1">'
CSS="$WORK/plain.css"
fill "$WORK/plain.src" "$WORK/plain.css" "$WORK/s/doc.bare.html"
python3 -I - "$WORK/s/doc.bare.html" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
for a, b in (('"duration-fast"', '"120ms"'), ('"duration-enter"', '"200ms"'), ('"easing-linear"', '"linear"'),
             ('"easing-enter"', '"cubic-bezier(0.2, 0, 0, 1)"'), ("var(--duration-fast)", "120ms"),
             ("var(--duration-enter)", "200ms"), ("var(--easing-linear)", "linear"),
             ("var(--easing-enter)", "cubic-bezier(0.2, 0, 0, 1)")):
    s = s.replace(a, b)
open(p, "w", encoding="utf-8").write(s)
PY
clean '모션 토큰이 없으면 시간과 이징을 값으로 적는다' "$WORK/s/doc.bare.html" '>저장<' '>보관<'
found "$WORK/s/doc.bare.html" motion-token 'background 의 #0055ff' '"background": "color-accent"' '"background": "#0055ff"'
unset CSS

printf '%s\n' '<!doctype html><html><head><script type="application/json" data-cc-motion>{"v": 1, "items": [], "none": []}</script></head><body></body></html>' > "$WORK/s/doc.none.html"
run check "$WORK/s/doc.none.html" --tokens "$WORK/tokens.css" --require
check "check: 모션도 이유도 없는 블록은 motion-spec" "$rc $(rules)" "1 motion-spec"

mutate "$DC" "$WORK/moved.html" '<body>' '<body>

'
run check "$DC" --tokens "$WORK/tokens.css"
mutate "$DC" "$WORK/a.html" 'data-motion="ring"' 'data-motion="ring ghost"'
mutate "$WORK/moved.html" "$WORK/b.html" 'data-motion="ring"' 'data-motion="ring ghost"'
run check "$WORK/a.html" --tokens "$WORK/tokens.css"; cut -d' ' -f3- "$WORK/out.txt" > "$WORK/a.txt"
run check "$WORK/b.html" --tokens "$WORK/tokens.css"; cut -d' ' -f3- "$WORK/out.txt" > "$WORK/b.txt"
if [[ -s "$WORK/a.txt" ]] && cmp -s "$WORK/a.txt" "$WORK/b.txt"; then pass "check: 줄이 밀려도 발견의 문면은 같다"; else fail "check: 줄이 밀리면 문면이 달라진다"; fi

# --- system ---------------------------------------------------------------------
cat > "$WORK/tokens.md" <<'EOF'
### 모션

- `--duration-fast` → `120ms` → 눌림
- `--duration-enter` → `200ms` → 등장
- `--duration-page` → `320ms` → 화면 전환
- `--duration-turn` → `800ms` → 진행 표시
- `--easing-enter` → `cubic-bezier(0.2, 0, 0, 1)` → 등장
- `--easing-linear` → `linear` → 진행 표시

### 동작 줄이기

- 등장과 퇴장: 짧은 페이드
EOF
printf '# 토큰\n' > "$WORK/plain.md"
run system "$WORK/tokens.css" "$WORK/tokens.md" --require
check "system: 짝이 맞으면 발견 0" "$rc $(cat "$WORK/out.txt" "$WORK/err.txt")" "0 "
run system "$WORK/plain.css" "$WORK/plain.md"
check "system: 모션이 없는 디자인 시스템은 발견 0" "$rc $(cat "$WORK/out.txt")" "0 "
run system "$WORK/plain.css" "$WORK/plain.md" --require
check "system: --require 면 토큰 둘과 섹션 둘이 없다고 낸다" "$rc $(rules) $(grep -c . "$WORK/out.txt")" "1 motion-system 4"
# sysfound <phrase> <css|md> <old> <new>
sysfound() {
  cp "$WORK/tokens.css" "$WORK/m.css"; cp "$WORK/tokens.md" "$WORK/m.md"
  mutate "$WORK/tokens.$2" "$WORK/m.$2" "$3" "$4"
  run system "$WORK/m.css" "$WORK/m.md" --require
  if [[ "$rc" == 1 && "$(rules)" == motion-system ]] && grep -qF -- "$1" "$WORK/out.txt"; then pass "system: $1"; else fail "system: $1 = ${rc} $(cat "$WORK/out.txt" "$WORK/err.txt")"; fi
}
sysfound '의 값이 tokens.css 와 다름' md '`120ms`' '`100ms`'
sysfound '--duration-page 가 ### 모션 에 없음' md '- `--duration-page` → `320ms` → 화면 전환
' ''
sysfound '이름 → 값 → 쓰임 꼴이 아님' md ' → 눌림' ''
sysfound '모션 토큰이 아님' md '`--duration-turn`' '`--duration-spin`'
sysfound '### 동작 줄이기 에 처분이 없음' md '- 등장과 퇴장: 짧은 페이드
' ''
sysfound '의 값이 시간이 아님' css '120ms' 'fast'
sysfound '동작 줄이기 래퍼가 있음' css ':root {' '@media (prefers-reduced-motion: reduce) { :root { --color-bg: #ffffff; } }
:root {'

# --- table ----------------------------------------------------------------------
run table "$DC" "$WORK/s/doc.old.html"
check "table: 종료 0" "$rc" "0"
grep -qxF '| panel-open | 등장 | 필터 패널 | click · 필터 버튼 | opacity 0 → 1, translateY 8px → 0px | duration-enter | easing-enter | 0ms | 1회 | 짧은 페이드 duration-fast | 버튼에서 나왔다는 관계를 보인다 |' "$WORK/out.txt" && pass "table: 모션마다 한 줄" || fail "table: $(cat "$WORK/out.txt")"
grep -qF '| 무한 | 없앰 |' "$WORK/out.txt" && pass "table: 무한 반복" || fail "table: 무한 반복이 없다"
grep -qF '스크롤 block 0%~100%' "$WORK/out.txt" && pass "table: 스크롤 구간" || fail "table: 스크롤 구간이 없다"
grep -qxF -- '- 표의 행 — 행이 많아 읽기를 방해한다' "$WORK/out.txt" && pass "table: 넣지 않은 곳과 이유" || fail "table: none 이 없다"
[[ "$(tail -n 1 "$WORK/out.txt")" == '모션 명세 없음' ]] && pass "table: 블록 없는 화면은 모션 명세 없음" || fail "table: 마지막 줄 = $(tail -n 1 "$WORK/out.txt")"

# --- lookup ---------------------------------------------------------------------
# The two helpers must find the same browser and isolate it the same way.
python3 -I - "$MOTION" "$CAPTURE" > "$WORK/lookup.txt" <<'PY'
import re, sys
m, c = (open(p, encoding="utf-8").read() for p in sys.argv[1:])
names = re.findall(r'"([^"]+)"', re.search(r"^CHROME_NAMES = \((.*?)\)", m, re.M | re.S).group(1))
print("names", names == re.search(r"for \w+ in (google-chrome [a-z -]+?);? *(?:do|\n)", c).group(1).split())
print("mac", re.search(r"^MAC_CHROME = '([^']+)'", m, re.M).group(1) == re.search(r"MAC_CHROME='([^']+)'", c).group(1))
args = re.findall(r'"(--[^"]+)"', re.search(r"^CHROME_ARGS = \((.*?)\)", m, re.M | re.S).group(1))
print("args", [a for a in args if a not in c])
PY
check "lookup: 탐색 순서와 격리 인자가 visual-capture.sh 와 같다" "$(tr '\n' ' ' < "$WORK/lookup.txt")" "names True mac True args [] "

# --- fake browser ---------------------------------------------------------------
# Answers the debugging pipe from a script of values: what the page would read
# is given per motion in FAKE_PLAN, every call is logged.
mkdir -p "$WORK/stub"
cat > "$WORK/stub/google-chrome" <<'PY'
#!/usr/bin/env python3
import base64, json, os, re, sys
plan = json.load(open(os.environ["FAKE_PLAN"], encoding="utf-8"))
log = open(os.environ["FAKE_LOG"], "a", encoding="utf-8")
log.write("argv " + " ".join(sys.argv[1:]) + "\n")
buf, reduce, at, pos = b"", False, 0.0, 0.0
base = {"opacity": 1, "transform": "none", "translate": "none", "scale": "none", "rotate": "none",
        "color": [0, 0, 0, 255], "background": [255, 255, 255, 255], "width": 100, "height": 50, "ow": 100, "oh": 50,
        "em": 16, "rem": 16, "vw": 800, "vh": 600}
def who(sel):
    for key in plan:
        if key in sel:
            return plan[key]
    return None
def answer(name, args):
    global at, pos
    log.write(f"js {name} {json.dumps(args, ensure_ascii=False)}\n")
    if name in ("ready", "settle", "scene", "focus", "set", "choose"):
        return True
    if name == "meet":
        return args[0] == args[1]
    if name == "stayed":
        return not plan.get("gone")
    if name == "point":
        return {"x": 5, "y": 5, "tag": "button", "type": "", "hit": True}
    if name == "color":
        return {"#ffffff": [255, 255, 255, 255], "#0055ff": [0, 85, 255, 255]}[args[0]]
    if name == "scroll":
        pos = args[3]
        return 300
    p = who(args[0])
    if p is None:
        return []
    if name == "motions":
        return [{"drawn": p.get("drawn", 1), "anims": [{"id": i, **a} for i, a in enumerate(p["reduced"] if reduce else p["anims"])]}]
    q = args[1] if name == "measure" else pos
    now, form = dict(base), {"scaleX": 1, "translateX": 0, "translateY": 0}
    for prop, (a, b) in p.get("values", {}).items():
        if prop in form:
            form[prop] = a + (b - a) * q
            now["transform"] = "matrix({scaleX}, 0, 0, 1, {translateX}, {translateY})".format(**form)
        elif isinstance(a, list):
            now[prop] = [x + (y - x) * q for x, y in zip(a, b)]
        else:
            now[prop] = a + (b - a) * q
    return [now]
while True:
    got = os.read(3, 65536)
    if not got:
        break
    buf += got
    while b"\0" in buf:
        one, buf = buf.split(b"\0", 1)
        m = json.loads(one)
        method, params, result = m["method"], m["params"], {}
        if method == "Target.createTarget":
            result = {"targetId": "t"}
        elif method == "Target.attachToTarget":
            result = {"sessionId": "s"}
        elif method == "Emulation.setEmulatedMedia":
            reduce = params["features"][0]["value"] == "reduce"
        elif method == "Animation.setPlaybackRate":
            log.write(f"rate {params['playbackRate']}\n")
        elif method == "Input.dispatchMouseEvent":
            log.write(f"mouse {params['type']}\n")
        elif method == "Page.navigate":
            log.write(f"open {params['url']}\n")
            path = params["url"][7:] if params["url"].startswith("file://") else ""
            if path:
                log.write("beside " + " ".join(sorted(os.listdir(os.path.dirname(path)))) + "\n")
        elif method == "Page.captureScreenshot":
            result = {"data": base64.b64encode(b"\x89PNG\r\n\x1a\n").decode()}
        elif method == "Runtime.evaluate":
            name, args = re.match(r"__ccMotion\.(\w+)\((.*)\)$", params["expression"], re.S).groups()
            result = {"result": {"value": answer(name, json.loads("[" + args + "]"))}}
        log.flush()
        os.write(4, json.dumps({"id": m["id"], "result": result}).encode() + b"\0")
PY
chmod +x "$WORK/stub/google-chrome"
# plan <out> [python statements over p] — what a build that follows the spec shows
plan() {
  python3 -I - "$1" "${2:-}" <<'PY'
import json, sys
def anim(kind, props, duration, easing="linear", frame="linear", repeat=1, scroll=False, turn=("", "")):
    return {"kind": kind, "props": props, "scroll": scroll, "duration": duration, "delay": 0, "repeat": repeat,
            "direction": "normal", "easing": easing,
            "frames": [{"at": i, "easing": frame, "transform": t, "rotate": ""} for i, t in enumerate(turn)]}
E = "cubic-bezier(0.2, 0, 0, 1)"
fade = [anim("CSSTransition", ["opacity"], 120)]
p = {
  "panel-open": {"anims": [anim("CSSTransition", ["opacity"], 200, E), anim("CSSTransition", ["transform"], 200, E)],
                 "reduced": fade, "values": {"opacity": [0, 1], "translateY": [8, 0]}},
  "panel-close": {"anims": [anim("CSSTransition", ["opacity"], 200, E), anim("CSSTransition", ["transform"], 200, E)],
                  "reduced": fade, "values": {"opacity": [1, 0], "translateY": [0, 8]}},
  "to-detail": {"anims": [anim("CSSTransition", ["transform"], 320, E)], "reduced": [], "values": {"translateX": [100, 0]}},
  "ring": {"anims": [anim("CSSAnimation", ["transform"], 800, repeat="infinite", turn=("rotate(0deg)", "rotate(360deg)"))], "reduced": []},
  "read": {"anims": [anim("CSSAnimation", ["transform"], 100, scroll=True)], "reduced": [], "values": {"scaleX": [0, 1]}},
  "button-hover": {"anims": [anim("CSSTransition", ["backgroundColor"], 120)], "reduced": [anim("CSSTransition", ["backgroundColor"], 120)],
                   "values": {"background": [[255, 255, 255, 255], [0, 85, 255, 255]]}},
  "sheet-open": {"anims": [anim("CSSTransition", ["opacity"], 200, E)], "reduced": [], "values": {"opacity": [0, 1]}},
}
exec(sys.argv[2])
json.dump(p, open(sys.argv[1], "w", encoding="utf-8"), ensure_ascii=False)
PY
}
# fake <plan> <args...> — rc, out.txt, $WORK/log.txt
fake() {
  local p=$1
  shift
  rc=0
  : > "$WORK/log.txt"
  rm -rf "$WORK/shots"; mkdir "$WORK/shots"
  env PATH="$WORK/stub:$PATH" FAKE_PLAN="$p" FAKE_LOG="$WORK/log.txt" "$MOTION" "$@" --out "$WORK/shots" --size 800x600 > "$WORK/out.txt" 2> "$WORK/err.txt" || rc=$?
}
verdicts() { awk -F'\t' '$1 == "대조" { printf "%s=%s ", $3, $4 }' "$WORK/out.txt"; }
said() { # <label> <id> <verdict> <phrase of the reason>
  local line
  line=$(awk -F'\t' -v i="$2" -v v="$3" '$1 == "대조" && $3 == i && $4 == v' "$WORK/out.txt")
  if [[ "$line" == *"$4"* ]]; then pass "$1"; else fail "$1 = ${rc} $(grep '^대조' "$WORK/out.txt" || true) $(cat "$WORK/err.txt")"; fi
}
printf 'runtime\n' > "$WORK/runtime.js"
plan "$WORK/ok.json"

fake "$WORK/ok.json" frames "$DC" --runtime "$WORK/runtime.js"
check "frames: 명세대로면 모두 일치" "$rc $(verdicts)" "0 panel-open=일치 panel-close=일치 to-detail=일치 ring=일치 read=일치 "
check "frames: 모션마다 장면 넷, 정한 이름" "$(ls "$WORK/shots" | tr '\n' ' ')" "$(for i in panel-close panel-open read ring to-detail; do printf 'home.%s.1-시작.png home.%s.2-중간.png home.%s.3-끝.png home.%s.4-줄이기.png ' "$i" "$i" "$i" "$i"; done)"
[[ "$(grep -c "^장면$TAB" "$WORK/out.txt")" == 20 ]] && pass "frames: 장면 경로를 찍는다" || fail "frames: 장면 줄 = $(grep -c '^장면' "$WORK/out.txt")"
grep -q '^beside screen.html support.js$' "$WORK/log.txt" && pass "frames: 런타임을 ./support.js 로 놓는다" || fail "frames: $(grep '^beside' "$WORK/log.txt" | sort -u)"
grep -q '^mouse mousePressed$' "$WORK/log.txt" && pass "frames: 계기를 실제 입력으로 일으킨다" || fail "frames: 누름이 없다"
grep -q '^rate 0$' "$WORK/log.txt" && pass "frames: 애니메이션 속도 0 으로 연다" || fail "frames: 속도 = $(grep '^rate' "$WORK/log.txt" | sort -u)"
argv=$(sed -n 's/^argv //p' "$WORK/log.txt")
case "$argv" in *"--proxy-server=127.0.0.1:9"*"--remote-debugging-pipe"*"--user-data-dir="*) pass "frames: 막힌 프록시와 임시 프로필로 띄운다" ;; *) fail "frames: argv = $argv" ;; esac
prof=$(printf '%s\n' "$argv" | sed -E 's/.*--user-data-dir=([^ ]+).*/\1/')
[[ -n "$prof" && ! -e "$prof" ]] && pass "frames: 임시 디렉터리를 지운다" || fail "frames: 남은 프로필 $prof"

fake "$WORK/ok.json" frames "$DC"
check "frames: 런타임이 없으면 누름 모션만 확인 못함" "$rc $(verdicts)" "0 panel-open=확인 못함 panel-close=확인 못함 to-detail=확인 못함 ring=일치 read=일치 "
said "frames: 그 이유는 런타임 없음" panel-close '확인 못함' '런타임 없음'

fake "$WORK/ok.json" frames "$PLAIN"
check "frames: 일반 화면도 재생한다" "$rc $(verdicts)" "0 button-hover=일치 sheet-open=일치 "
said "frames: set 재생은 이유에 적는다" sheet-open '일치' '상태를 직접 바꿔 재생'
grep -qF 'js set [".sheet", "data-state", "open"]' "$WORK/log.txt" && pass "frames: set 의 속성을 바꾼다" || fail "frames: set 호출이 없다"

# off <label> <id> <verdict> <phrase> <plan edit>
# The plays mostly wait and share nothing, so eight run at once, each in its own
# directory; off_judge reads the results in the order they were given.
off_n=0
off() {
  off_n=$((off_n + 1))
  local d="$WORK/off.$off_n"
  mkdir -p "$d/shots"
  printf '%s\n' "$1" "$2" "$3" "$4" > "$d/case"
  plan "$d/plan.json" "$5"
  (
    rc=0
    env PATH="$WORK/stub:$PATH" FAKE_PLAN="$d/plan.json" FAKE_LOG="$d/log.txt" "$MOTION" frames "$DC" --runtime "$WORK/runtime.js" --out "$d/shots" --size 800x600 > "$d/out.txt" 2> "$d/err.txt" || rc=$?
    printf '%s\n' "$rc" > "$d/rc"
  ) &
  if [[ $((off_n % 8)) == 0 ]]; then wait; fi
}
off_judge() {
  local i d label id verdict phrase
  wait
  for ((i = 1; i <= off_n; i++)); do
    d="$WORK/off.$i"
    { IFS= read -r label; IFS= read -r id; IFS= read -r verdict; IFS= read -r phrase; } < "$d/case"
    cp "$d/out.txt" "$WORK/out.txt"
    cp "$d/err.txt" "$WORK/err.txt"
    rc=$(cat "$d/rc")
    said "frames: $label" "$id" "$verdict" "$phrase"
  done
}
off '시간이 다르면 어긋남' panel-open '어긋남' '시간 300ms (명세 200ms)' 'for a in p["panel-open"]["anims"]: a["duration"] = 300'
off '반복이 다르면 어긋남' ring '어긋남' '반복 3 (명세 infinite)' 'p["ring"]["anims"][0]["repeat"] = 3'
off '이징이 다르면 어긋남' to-detail '어긋남' '이징 ease (명세 easing-enter)' 'p["to-detail"]["anims"][0]["easing"] = "ease"'
off '키프레임의 이징을 읽는다' ring '어긋남' '이징 ease-in' 'p["ring"]["anims"][0]["frames"][0]["easing"] = "ease-in"'
off '길이 1px 까지는 같다' panel-open '일치' '명세와 같음' 'p["panel-open"]["values"]["translateY"] = [9, 0]'
off '길이가 1px 넘게 다르면 어긋남' panel-open '어긋남' '0% 의 translateY 10 (명세 8)' 'p["panel-open"]["values"]["translateY"] = [10, 0]'
off '비율 0.02 까지는 같다' panel-close '일치' '명세와 같음' 'p["panel-close"]["values"]["opacity"] = [0.98, 0]'
off '비율이 0.02 넘게 다르면 어긋남' panel-close '어긋남' '0% 의 opacity 0.9 (명세 1)' 'p["panel-close"]["values"]["opacity"] = [0.9, 0]'
off '회전각은 키프레임에서 읽는다' ring '어긋남' '100% 의 rotate 180 (명세 360)' 'p["ring"]["anims"][0]["frames"][1]["transform"] = "rotate(180deg)"'
off '스크롤 중간이 다르면 어긋남' read '어긋남' '50% 의 scaleX' 'p["read"]["values"]["scaleX"] = [0, 0.5]'
off '줄였는데 움직이면 어긋남' ring '어긋남' '동작 줄이기에서 transform 가 움직임' 'p["ring"]["reduced"] = p["ring"]["anims"]'
off '짧은 페이드가 없으면 어긋남' panel-open '어긋남' '짧은 페이드가 없음' 'p["panel-open"]["reduced"] = []'
off '움직임이 없으면 어긋남' to-detail '어긋남' '움직임이 일어나지 않음' 'p["to-detail"]["anims"] = []'
off '프레임마다 그리는 스크립트는 확인 못함' to-detail '확인 못함' '프레임마다 직접 그림' 'p["to-detail"]["anims"] = []; p["to-detail"]["drawn"] = 9'
off '다른 문서로 가면 확인 못함' panel-open '확인 못함' '문서 이동' 'p["gone"] = True'
off '명세에 없는 속성이 움직이면 어긋남' to-detail '어긋남' '명세에 없는 움직임 opacity' 'p["to-detail"]["anims"].append(anim("CSSTransition", ["opacity"], 320, E)); p["to-detail"]["values"]["opacity"] = [0, 1]'
off '같은 transform 안의 명세 없는 확대도 어긋남' panel-close '어긋남' '명세에 없는 움직임 scaleX' 'p["panel-close"]["values"]["scaleX"] = [1, 0.9]'
off '허용 오차 안의 변화는 움직임이 아님' to-detail '일치' '명세와 같음' 'p["to-detail"]["anims"].append(anim("CSSTransition", ["opacity"], 320, E)); p["to-detail"]["values"]["opacity"] = [0.99, 1]'
off '스크롤에 딸린 명세 없는 움직임도 어긋남' read '어긋남' '명세에 없는 움직임 opacity' 'p["read"]["anims"][0]["props"].append("opacity"); p["read"]["values"]["opacity"] = [0, 1]'
off '줄였는데 명세에 없는 속성이 움직이면 어긋남' ring '어긋남' '동작 줄이기에서 opacity 가 움직임' 'p["ring"]["reduced"] = fade'
off_judge

# The easing reader itself, on the forms a browser writes back.
python3 -I - "$MOTION" > "$WORK/ease.txt" <<'PY'
import sys
m = {"__name__": "motion"}
exec(compile(open(sys.argv[1], encoding="utf-8").read(), sys.argv[1], "exec"), m)
e, same, at = m["to_ease"], m["same_ease"], m["ease_at"]
def show(name, got):
    print(name, got)
show("브라우저가 채운 백분율", same(e("linear(0, 0.25, 1)"), e("linear(0 0%, 0.25 50%, 1 100%)")))
show("반올림한 백분율", same(e("linear(0, .2, .7, 1)"), e("linear(0 0%, 0.2 33.3333%, 0.7 66.6667%, 1 100%)")))
show("백분율 둘은 정지점 둘", same(e("linear(0, 0.5 25% 75%, 1)"), e("linear(0 0%, 0.5 25%, 0.5 75%, 1 100%)")))
show("값 앞의 백분율", same(e("linear(0, 25% 0.5, 1)"), e("linear(0, 0.5 25%, 1)")))
show("뒤로 가는 위치", same(e("linear(0, 0.5 60%, 0.8 40%, 1)"), e("linear(0, 0.5 60%, 0.8 60%, 1)")))
show("직선", same(e("linear(0, 1)"), e("linear")) and same(e("linear"), e("linear(0, 0.5, 1)")))
show("다른 값", same(e("linear(0, 0.25, 1)"), e("linear(0, 0.3, 1)")))
show("다른 위치", same(e("linear(0, 0.25 40%, 1)"), e("linear(0, 0.25, 1)")))
show("곡선과 계단", same(e("linear(0, 0.25, 1)"), e("ease")) or same(e("steps(2)"), e("linear(0, 1)")))
show("중간값", round(at(e("linear(0, 0.25, 1)"), 0.75), 6))
show("읽을 수 없는 꼴", [e("linear()"), e("linear(0, 10% 0.5 20%, 1)"), e("linear(a, 1)")])
PY
check "easing: linear() 를 값으로 풀어 비교한다" "$(cat "$WORK/ease.txt")" "브라우저가 채운 백분율 True
반올림한 백분율 True
백분율 둘은 정지점 둘 True
값 앞의 백분율 True
뒤로 가는 위치 True
직선 True
다른 값 False
다른 위치 False
곡선과 계단 False
중간값 0.625
읽을 수 없는 꼴 [None, None, None]"

mutate "$DC" "$WORK/s/doc.bad.html" '"kind": "퇴장"' '"kind": "나감"'
fake "$WORK/ok.json" frames "$WORK/s/doc.bad.html" --runtime "$WORK/runtime.js"
said "frames: 형식이 틀린 항목은 확인 못함" panel-close '확인 못함' '명세 형식 오류'
said "frames: 나머지 항목은 그대로 잰다" ring '일치' '명세와 같음'
mutate "$DC" "$WORK/s/doc.blur.html" '"frames": [{"at": 0, "rotate": "0deg"}' '"frames": [{"at": 0, "filter": "blur(2px)", "rotate": "0deg"}'
fake "$WORK/ok.json" frames "$WORK/s/doc.blur.html" --runtime "$WORK/runtime.js"
said "frames: 대조하지 않는 속성은 확인 못함" ring '확인 못함' '대조하지 않는 속성 filter'

# --- compare --------------------------------------------------------------------
mkdir -p "$WORK/build/orders"
printf '%s\n' '<!doctype html><p>a</p>' > "$WORK/build/index.html"
cp "$WORK/build/index.html" "$WORK/build/orders/index.html"
cat > "$WORK/map.json" <<'EOF'
{"v": 1, "items": {
  "panel-open": {"path": "/orders/", "target": "#panel-open", "trigger": "#filter", "before": [{"on": "hover", "selector": "#tab"}]},
  "panel-close": {"path": "/orders/", "target": "#panel-close", "trigger": "#filter"},
  "ring": {"path": "/", "target": ".ring"},
  "read": {"path": "/gone.html", "target": ".read", "scroller": "main"}}}
EOF
fake "$WORK/ok.json" compare "$DC" --root "$WORK/build" --map "$WORK/map.json"
check "compare: 맵에 있는 모션을 대조한다" "$rc $(verdicts)" "0 panel-open=일치 panel-close=일치 to-detail=확인 못함 ring=일치 read=확인 못함 "
said "compare: 맵에 없는 id 는 확인 못함" to-detail '확인 못함' '맵에 없는 id'
said "compare: 빌드에 없는 경로는 확인 못함" read '확인 못함' '/gone.html 가 없음'
grep -qE '^open http://127\.0\.0\.1:[0-9]+/orders/$' "$WORK/log.txt" && pass "compare: 빌드를 루프백으로 서빙한 주소를 연다" || fail "compare: $(grep '^open' "$WORK/log.txt" | sort -u)"
grep -qF 'js point ["#tab"]' "$WORK/log.txt" && pass "compare: before 의 조작을 먼저 한다" || fail "compare: before 가 돌지 않았다"
plan "$WORK/off.json" 'p["ring"]["anims"][0]["duration"] = 700'
fake "$WORK/off.json" compare "$DC" --root "$WORK/build" --map "$WORK/map.json"
said "compare: 구현의 시간이 다르면 어긋남" ring '어긋남' '시간 700ms (명세 800ms)'

badmap() { # <label> <json>
  printf '%s\n' "$2" > "$WORK/bad.json"
  fake "$WORK/ok.json" compare "$DC" --root "$WORK/build" --map "$WORK/bad.json"
  if [[ "$rc" == 2 ]] && grep -q -- '--map 문법 오류' "$WORK/err.txt"; then pass "compare: 맵 오류 — $1"; else fail "compare: 맵 오류 — $1 = ${rc} $(cat "$WORK/err.txt")"; fi
}
badmap 'JSON 이 아님' '{'
badmap 'v 가 1 이 아님' '{"v": 2, "items": {}}'
badmap 'target 이 없음' '{"v": 1, "items": {"ring": {"path": "/"}}}'
badmap 'path 가 / 로 시작하지 않음' '{"v": 1, "items": {"ring": {"path": "a", "target": "b"}}}'
badmap '모르는 키' '{"v": 1, "items": {"ring": {"path": "/", "target": "b", "to": 1}}}'
badmap 'before 의 on 이 정한 값이 아님' '{"v": 1, "items": {"ring": {"path": "/", "target": "b", "before": [{"on": "loop", "selector": "c"}]}}}'

# --- usage ----------------------------------------------------------------------
fake "$WORK/ok.json" frames "$WORK/s/doc.old.html"
check "frames: 블록 없는 화면은 대조 없음" "$rc $(cat "$WORK/out.txt")" "0 대조 없음 — 모션 명세 없음"
mkdir -p "$WORK/empty" "$WORK/repo"
rc=0; env PATH="$WORK/stub:$PATH" "$MOTION" compare "$DC" --root "$WORK/empty" --map "$WORK/map.json" --out "$WORK/shots" > "$WORK/out.txt" 2>&1 || rc=$?
check "compare: 빌드에 index.html 이 없으면 비교 안 함" "$rc $(cat "$WORK/out.txt")" "1 비교 안 함 — --root 에 index.html 이 없다"
(cd "$WORK/repo" && git init -q)
run frames "$DC" --out "$WORK/repo"
[[ "$rc" == 2 ]] && grep -q 'git 트리 밖' "$WORK/err.txt" && pass "usage: git 트리 안 --out 은 2" || fail "usage: 트리 안 --out = ${rc}"
run frames "$DC" --out "$WORK/nowhere"
check "usage: 없는 --out 은 2" "$rc" "2"
run frames "$DC" --out "$WORK/shots" --size 800
check "usage: 틀린 --size 는 2" "$rc" "2"
run frames "$DC" --out "$WORK/shots" --runtime "$WORK/none.js"
check "usage: 없는 --runtime 은 2" "$rc" "2"
run frob "$DC"
check "usage: 모르는 하위 명령은 2" "$rc" "2"
run check "$DC"
check "usage: --tokens 없는 check 는 2" "$rc" "2"
run check "$WORK/none.html" --tokens "$WORK/tokens.css"
check "usage: 없는 화면은 2" "$rc" "2"

mkdir -p "$WORK/bare"
for tool in python3 git env sh; do ln -s "$(command -v "$tool")" "$WORK/bare/$tool"; done
sed "s|^MAC_CHROME = .*|MAC_CHROME = '$WORK/no chrome'|" "$MOTION" > "$WORK/nomac.py"
chmod +x "$WORK/nomac.py"
rc=0; env PATH="$WORK/bare" "$WORK/nomac.py" frames "$DC" --out "$WORK/shots" > "$WORK/out.txt" 2>&1 || rc=$?
check "frames: Chrome 이 없으면 비교 안 함 (1)" "$rc $(cat "$WORK/out.txt")" "1 비교 안 함 — Chrome 없음"
rm "$WORK/bare/python3"
rc=0; env PATH="$WORK/bare" "$WORK/nomac.py" frames "$DC" --out "$WORK/shots" > "$WORK/out.txt" 2>&1 || rc=$?
check "frames: python3 이 없으면 비교 안 함 (1)" "$rc $(cat "$WORK/out.txt")" "1 비교 안 함 — python3 없음"
rc=0; env PATH="$WORK/bare" "$WORK/nomac.py" check "$DC" --tokens "$WORK/tokens.css" > "$WORK/out.txt" 2>&1 || rc=$?
check "check: python3 이 없으면 2" "$rc" "2"

# --- real play ------------------------------------------------------------------
# A runtime stand-in that fills the holes and rerenders on setState, so the DC
# screen can be pressed without the canvas runtime. The six plays share
# nothing and run at once.
cat > "$WORK/dc-runtime.js" <<'EOF'
document.addEventListener("DOMContentLoaded", () => {
  const code = document.querySelector("script[data-dc-script]").textContent, holes = [];
  class DCLogic { setState(s) { this.state = { ...this.state, ...s }; paint(); } }
  const Component = new Function("DCLogic", code + "; return Component")(DCLogic), c = new Component();
  for (const el of document.querySelectorAll("x-dc *")) for (const a of [...el.attributes]) {
    const m = a.value.match(/^\{\{(\w+)\}\}$/);
    if (!m) continue;
    el.removeAttribute(a.name);
    if (a.name.startsWith("on")) el.addEventListener(a.name.slice(2), () => c.renderVals()[m[1]]());
    else holes.push([el, a.name, m[1]]);
  }
  function paint() { const v = c.renderVals(); for (const [el, n, k] of holes) el.setAttribute(n, v[k]); }
  paint();
});
EOF
# The build shows the plain screen's motions under its own names, the sheet
# opened by script and 100ms too slow.
mkdir -p "$WORK/app"
cat > "$WORK/app/index.html" <<'EOF'
<!doctype html><html><head><meta charset="utf-8"><style>
#save { width: 80px; height: 44px; background: #ffffff; transition: background-color 120ms linear; }
#save:hover { background: #0055ff; }
#sheet { height: 80px; opacity: 0; transition: opacity 300ms cubic-bezier(0.2, 0, 0, 1); }
#sheet.on { opacity: 1; }
@media (prefers-reduced-motion: reduce) { #sheet { transition: none; } }
</style></head><body><button id="save" onclick="document.getElementById('sheet').className = 'on'">저장</button><div id="sheet">시트</div></body></html>
EOF
printf '%s\n' '{"v": 1, "items": {"button-hover": {"path": "/", "target": "#save"}, "sheet-open": {"path": "/index.html", "target": "#sheet", "trigger": "#save"}}}' > "$WORK/app-map.json"
# Motions that begin with an earlier one: an endless ring on another element, a
# pulse on the element the earlier motion fades, one that begins only when a
# fade ends, and two motions of one element from page load. `stray` moves more
# than its spec says.
cat > "$WORK/s/doc.chain.html" <<'EOF'
<!doctype html>
<html lang="ko"><head><meta charset="utf-8">
<style data-cc-tokens>
:root { --color-bg: #ffffff; --bounce: linear(0, 0.25, 1); }
</style>
<script type="application/json" data-cc-motion>
{"v": 1,
 "items": [
  {"id": "card-in", "kind": "등장", "element": "카드",
   "trigger": {"on": "click", "by": "버튼", "set": {"target": ".root", "attr": "data-state", "value": "open"}},
   "frames": [{"at": 0, "opacity": 0}, {"at": 100, "opacity": 1}], "duration": "200ms", "easing": "linear",
   "reduced": {"do": "짧은 페이드", "duration": "120ms"}, "why": "가"},
  {"id": "card-pulse", "kind": "진행 표시", "element": "카드", "trigger": {"on": "loop", "after": "card-in"},
   "frames": [{"at": 0, "opacity": 1}, {"at": 100, "opacity": 0.5}], "duration": "800ms", "easing": "linear", "delay": "200ms",
   "repeat": "infinite", "reduced": {"do": "없앰"}, "why": "나"},
  {"id": "ring", "kind": "진행 표시", "element": "고리", "trigger": {"on": "loop", "after": "card-in"},
   "frames": [{"at": 0, "rotate": "0deg"}, {"at": 100, "rotate": "360deg"}], "duration": "800ms", "easing": "linear",
   "repeat": "infinite", "reduced": {"do": "없앰"}, "why": "다"},
  {"id": "note-in", "kind": "등장", "element": "알림", "trigger": {"on": "enter", "after": "card-in"},
   "frames": [{"at": 0, "translateX": "10px"}, {"at": 100, "translateX": "0px"}], "duration": "300ms", "easing": "linear(0, 0.25, 1)",
   "reduced": {"do": "즉시"}, "why": "라"},
  {"id": "logo-in", "kind": "등장", "element": "로고", "trigger": {"on": "enter"},
   "frames": [{"at": 0, "opacity": 0}, {"at": 100, "opacity": 1}], "duration": "200ms", "easing": "linear",
   "reduced": {"do": "즉시"}, "why": "마"},
  {"id": "logo-turn", "kind": "진행 표시", "element": "로고", "trigger": {"on": "loop", "after": "logo-in"},
   "frames": [{"at": 0, "rotate": "0deg"}, {"at": 100, "rotate": "360deg"}], "duration": "800ms", "easing": "linear",
   "repeat": "infinite", "reduced": {"do": "없앰"}, "why": "바"},
  {"id": "stray", "kind": "등장", "element": "표", "trigger": {"on": "enter"},
   "frames": [{"at": 0, "opacity": 0}, {"at": 100, "opacity": 1}], "duration": "200ms", "easing": "linear",
   "reduced": {"do": "즉시"}, "why": "사"}
 ]}
</script>
<style>
@keyframes in { from { opacity: 0; } to { opacity: 1; } }
@keyframes pulse { from { opacity: 1; } to { opacity: 0.5; } }
@keyframes turn { from { transform: rotate(0deg); } to { transform: rotate(360deg); } }
@keyframes slide { from { transform: translateX(10px); } to { transform: none; } }
@keyframes grow { from { opacity: 0; transform: rotate(3deg) scale(0.8); color: var(--color-bg); } to { opacity: 1; transform: rotate(3deg); color: var(--color-bg); } }
div { height: 20px; width: 20px; }
.card { opacity: 0; }
[data-state="open"] .card { opacity: 1; animation: in 200ms linear, pulse 800ms linear 200ms infinite; }
[data-state="open"] .ring { animation: turn 800ms linear infinite; }
.note.on { animation: slide 300ms var(--bounce); }
.logo { animation: in 200ms linear, turn 800ms linear infinite; }
.stray { animation: grow 200ms linear; }
@media (prefers-reduced-motion: reduce) {
  [data-state="open"] .card { animation: in 120ms linear; }
  [data-state="open"] .ring, .note.on, .logo, .stray { animation: none; }
}
</style></head><body>
<div class="root" data-state="closed"><button data-motion-trigger="card-in">버튼</button>
<div class="card" data-motion="card-in card-pulse"></div>
<div class="ring" data-motion="ring"></div>
<div class="note" data-motion="note-in"></div></div>
<div class="logo" data-motion="logo-in logo-turn"></div>
<div class="stray" data-motion="stray"></div>
<script>document.querySelector(".card").addEventListener("animationend", () => document.querySelector(".note").classList.add("on"));</script>
</body></html>
EOF
# Motions one element's other animations could hide: a notice whose way out keeps
# its last value over its way in, a move beside a named size change, and one that
# is only the same percentage of the changing size.
cat > "$WORK/s/doc.over.html" <<'EOF'
<!doctype html>
<html lang="ko"><head><meta charset="utf-8">
<style data-cc-tokens>:root { --color-bg: #ffffff; }</style>
<script type="application/json" data-cc-motion>
{"v": 1,
 "items": [
  {"id": "toast-in", "kind": "등장", "element": "알림", "trigger": {"on": "enter"},
   "frames": [{"at": 0, "opacity": 0}, {"at": 100, "opacity": 1}], "duration": "200ms", "easing": "linear",
   "reduced": {"do": "즉시"}, "why": "가"},
  {"id": "toast-out", "kind": "퇴장", "element": "알림", "trigger": {"on": "enter", "after": "toast-in"},
   "frames": [{"at": 0, "opacity": 1}, {"at": 100, "opacity": 0}], "duration": "200ms", "easing": "linear", "delay": "3000ms",
   "reduced": {"do": "즉시"}, "why": "나"},
  {"id": "unfold", "kind": "등장", "element": "목록", "trigger": {"on": "enter"},
   "frames": [{"at": 0, "height": "20px"}, {"at": 100, "height": "100px"}], "duration": "200ms", "easing": "linear",
   "reduced": {"do": "즉시"}, "why": "다"},
  {"id": "swell", "kind": "등장", "element": "가운데 상자", "trigger": {"on": "enter"},
   "frames": [{"at": 0, "height": "20px", "scaleX": 0.8}, {"at": 100, "height": "100px", "scaleX": 1}], "duration": "200ms", "easing": "linear",
   "reduced": {"do": "즉시"}, "why": "라"}
 ]}
</script>
<style>
@keyframes in { from { opacity: 0; } to { opacity: 1; } }
@keyframes out { from { opacity: 1; } to { opacity: 0; } }
@keyframes unfold { from { height: 20px; transform: translateX(300px); } to { height: 100px; transform: none; } }
@keyframes swell { from { height: 20px; transform: translateY(-50%) scaleX(0.8); } to { height: 100px; transform: translateY(-50%); } }
div { width: 20px; height: 20px; }
.toast { animation: in 200ms linear, out 200ms linear 3s forwards; }
.list { animation: unfold 200ms linear; }
.box { animation: swell 200ms linear; }
@media (prefers-reduced-motion: reduce) { .toast, .list, .box { animation: none; } }
</style></head><body>
<div class="toast" data-motion="toast-in toast-out"></div>
<div class="list" data-motion="unfold"></div>
<div class="box" data-motion="swell"></div>
</body></html>
EOF
# The chain screen as a build whose map names one element by two selectors.
mkdir -p "$WORK/chain"
cp "$WORK/s/doc.chain.html" "$WORK/chain/index.html"
printf '%s\n' '{"v": 1, "items": {"logo-in": {"path": "/", "target": ".logo"}, "logo-turn": {"path": "/", "target": "body > .logo"}}}' > "$WORK/chain-map.json"
mkdir -p "$WORK/r1" "$WORK/r2" "$WORK/r3" "$WORK/r4" "$WORK/r5" "$WORK/r6"
"$MOTION" frames "$DC" --runtime "$WORK/dc-runtime.js" --out "$WORK/r1" --size 800x600 > "$WORK/r1.txt" 2>&1 &
p1=$!
"$MOTION" frames "$PLAIN" --out "$WORK/r2" --size 800x600 > "$WORK/r2.txt" 2>&1 &
p2=$!
"$MOTION" compare "$PLAIN" --root "$WORK/app" --map "$WORK/app-map.json" --out "$WORK/r3" --size 800x600 > "$WORK/r3.txt" 2>&1 &
p3=$!
"$MOTION" frames "$WORK/s/doc.chain.html" --out "$WORK/r4" --size 800x600 > "$WORK/r4.txt" 2>&1 &
p4=$!
"$MOTION" frames "$WORK/s/doc.over.html" --out "$WORK/r5" --size 800x600 > "$WORK/r5.txt" 2>&1 &
p5=$!
"$MOTION" compare "$WORK/s/doc.chain.html" --root "$WORK/chain" --map "$WORK/chain-map.json" --out "$WORK/r6" --size 800x600 > "$WORK/r6.txt" 2>&1 &
p6=$!
r4=0; wait "$p4" || r4=$?
r5=0; wait "$p5" || r5=$?
r6=0; wait "$p6" || r6=$?
r1=0; wait "$p1" || r1=$?
r2=0; wait "$p2" || r2=$?
r3=0; wait "$p3" || r3=$?
if grep -qxF '비교 안 함 — Chrome 없음' "$WORK/r1.txt"; then
  echo "SKIP: 이 기계에 Chrome 이 없어 실제 재생을 건너뛰었다"
else
  cp "$WORK/r1.txt" "$WORK/out.txt"
  check "real: DC 화면의 다섯 모션이 명세와 같다" "$r1 $(verdicts)" "0 panel-open=일치 panel-close=일치 to-detail=일치 ring=일치 read=일치 "
  [[ "$(verdicts)" == *어긋남* || "$(verdicts)" == *못함* || "$r1" != 0 ]] && cat "$WORK/r1.txt" >&2
  if cmp -s "$WORK/r1/home.panel-open.1-시작.png" "$WORK/r1/home.panel-open.3-끝.png"; then fail "real: 시작과 끝 장면이 같다"; else pass "real: 시작과 끝 장면이 다르다"; fi
  cp "$WORK/r2.txt" "$WORK/out.txt"
  check "real: 일반 화면의 두 모션이 명세와 같다" "$r2 $(verdicts)" "0 button-hover=일치 sheet-open=일치 "
  [[ "$(verdicts)" == *어긋남* || "$(verdicts)" == *못함* || "$r2" != 0 ]] && cat "$WORK/r2.txt" >&2
  cp "$WORK/r3.txt" "$WORK/out.txt"
  check "real: 웹 구현의 같은 모션과 느린 모션을 가른다" "$r3 $(verdicts)" "0 button-hover=일치 sheet-open=어긋남 "
  rc=$r3; said "real: 어긋난 까닭은 시간이다" sheet-open '어긋남' '시간 300ms (명세 200ms)'
  cp "$WORK/r4.txt" "$WORK/out.txt"
  check "real: 앞선 모션과 함께 시작하는 모션도 제 것만 가려 잰다" "$r4 $(verdicts)" "0 card-in=일치 card-pulse=일치 ring=일치 note-in=일치 logo-in=일치 logo-turn=일치 stray=어긋남 "
  check "real: 명세에 없는 확대만 이름을 댄다" "$(awk -F'\t' '$3 == "stray" { print $5 }' "$WORK/out.txt")" '명세에 없는 움직임 scaleX, scaleY'
  [[ "$(verdicts)" == *어긋남*어긋남* || "$(verdicts)" == *못함* || "$r4" != 0 ]] && cat "$WORK/r4.txt" >&2
  cp "$WORK/r5.txt" "$WORK/out.txt"
  check "real: 끝 값을 붙드는 다른 모션과 크기를 따르는 이동을 가려 잰다" "$r5 $(verdicts)" "0 toast-in=일치 toast-out=일치 unfold=어긋남 swell=일치 "
  check "real: 크기와 함께 일어난 명세 없는 이동도 이름을 댄다" "$(awk -F'\t' '$3 == "unfold" { print $5 }' "$WORK/out.txt")" '명세에 없는 움직임 translateX'
  [[ "$(verdicts)" == *어긋남*어긋남* || "$(verdicts)" == *못함* || "$r5" != 0 ]] && cat "$WORK/r5.txt" >&2
  cp "$WORK/r6.txt" "$WORK/out.txt"
  check "real: 맵의 두 선택자가 고른 한 요소를 알아본다" "$r6 $(verdicts)" "0 card-in=확인 못함 card-pulse=확인 못함 ring=확인 못함 note-in=확인 못함 logo-in=일치 logo-turn=일치 stray=확인 못함 "
  [[ "$(verdicts)" == *어긋남* || "$r6" != 0 ]] && cat "$WORK/r6.txt" >&2
fi

echo
echo "test-visual-motion: ${passed} passed, ${failures} failed"
[[ "$failures" == 0 ]] || exit 1
