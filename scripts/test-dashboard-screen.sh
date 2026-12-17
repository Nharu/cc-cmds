#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The run dashboard's screen: the three static files the server hands out, read
# as text, and the two page routes served by a `preview` server over a fixture
# root.
#
# The server sends `Content-Security-Policy: default-src 'self'`, so the screen
# builds every node with DOM calls and loads nothing from outside. The static
# cases below hold that from the file side: a pattern the policy would refuse,
# or an address outside the page, fails here before a browser ever sees it.
#
# THE PREVIEW SERVER THIS SUITE STARTS IS STOPPED. `preview` writes no server
# record, so the exit trap stops it by the pid this suite holds.
#
# Usage: bash scripts/test-dashboard-screen.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
DASH="$ORCH/dashboard.py"
SCREEN="$ORCH/dashboard"
. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-dashboard-screen.XXXXXX")
XDG_STATE_HOME="$WORK/state"
export XDG_STATE_HOME
mkdir -p "$XDG_STATE_HOME/cc-cmds/run"

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }

if ! command -v python3 >/dev/null 2>&1; then
  bad "python3" "python3 를 찾지 못했다 — 이 스위트는 한 줄도 돌 수 없다"
  exit 1
fi
if ! command -v curl >/dev/null 2>&1; then
  bad "curl" "curl 을 찾지 못했다 — 페이지 경로를 잴 수 없다"
  exit 1
fi

pyq() { PYTHONDONTWRITEBYTECODE=1 python3 "$@"; }

wait_gone() {
  [ -n "${1:-}" ] || return 0
  wait_pid_gone "$1"
}
free_port() {
  pyq -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}
cleanup() {
  [ -n "${PREVIEW_PID:-}" ] && kill "$PREVIEW_PID" 2>/dev/null
  fx_reap
  rm -rf "$WORK"
}
trap cleanup EXIT

get() {
  # get <port> <path> — status code on stdout, body in $WORK/body.
  curl -s --path-as-is -o "$WORK/body" -w '%{http_code}' --max-time 10 \
    -H 'X-CC-Poll: 1' "http://127.0.0.1:$1$2"
}

# hits <fixed-string> <file…> — how many lines of those files carry the string.
hits() {
  local needle="$1"; shift
  { grep -F -h -- "$needle" "$@" 2>/dev/null || true; } | wc -l | tr -d ' '
}

FILES=("$SCREEN/index.html" "$SCREEN/app.js" "$SCREEN/app.css")
for f in "${FILES[@]}"; do
  [ -s "$f" ] || bad "정적 파일 ${f##*/}" "비었거나 없다"
done

# ---------------------------------------------------------------------------
# S1 — nothing the policy refuses, comments included.
# ---------------------------------------------------------------------------
for pat in 'style=' '<style' 'innerHTML' 'insertAdjacentHTML' 'eval('; do
  for f in "${FILES[@]}"; do
    check "S1 ${f##*/} 에 '$pat' 이 없다" "$(hits "$pat" "$f")" "0"
  done
done

# ---------------------------------------------------------------------------
# S2 — the light theme only.
# ---------------------------------------------------------------------------
check "S2 app.css 에 prefers-color-scheme 이 없다" "$(hits 'prefers-color-scheme' "$SCREEN/app.css")" "0"

# ---------------------------------------------------------------------------
# S3 — no address outside the page; app.js holds the SVG namespace alone.
# ---------------------------------------------------------------------------
for f in "$SCREEN/index.html" "$SCREEN/app.css"; do
  check "S3 ${f##*/} 에 http:// 가 없다" "$(hits 'http://' "$f")" "0"
  check "S3 ${f##*/} 에 https:// 가 없다" "$(hits 'https://' "$f")" "0"
done
check "S3 app.js 에 https:// 가 없다" "$(hits 'https://' "$SCREEN/app.js")" "0"
check "S3 app.js 의 http:// 는 SVG 이름공간 상수 하나뿐이다" \
  "$(pyq -c 'import re,sys
t=open(sys.argv[1],encoding="utf-8").read()
print(" ".join(m.group(0) for m in re.finditer(r"http://[^\"'"'"'\s)]*", t)))' "$SCREEN/app.js")" \
  "http://www.w3.org/2000/svg"

# ---------------------------------------------------------------------------
# S4 — a preview server over a fixture root serves index.html on both routes.
# ---------------------------------------------------------------------------
fx_mkrun screen-run; fx_ledger_path; fx_segment S1 실행중
PP=$(free_port)
env -u CI -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID XDG_STATE_HOME="$XDG_STATE_HOME" \
  PYTHONDONTWRITEBYTECODE=1 python3 "$DASH" preview --port "$PP" 2>"$WORK/preview.err" &
PREVIEW_PID=$!
healthz_up() { [ "$(get "$PP" /healthz)" = "200" ]; }
wait_until healthz_up
check "S4 preview 가 /healthz 에 답한다" "$(get "$PP" /healthz)" "200"
for path in / /run/screen-run; do
  check "S4 $path 가 200 이다" "$(get "$PP" "$path")" "200"
  check "S4 $path 의 본문이 index.html 이다" \
    "$(cmp -s "$WORK/body" "$SCREEN/index.html" && printf 같음 || printf 다름)" "같음"
done
kill "$PREVIEW_PID" 2>/dev/null
wait_gone "$PREVIEW_PID"
PREVIEW_PID=""

# ---------------------------------------------------------------------------
# S5 — source shapes the real-data capture found wrong: the goal link truncates
# only as a block, the band carries the detail navigation, a stopped poll says
# so, and the result line does not print its time twice.
# ---------------------------------------------------------------------------
check "S5 목표 링크가 블록이라 말줄임이 먹는다" "$(hits '.row-link { display: block;' "$SCREEN/app.css")" "1"
check "S5 app.js 가 머리 띠의 상세 탐색을 채운다" "$(hits 'getElementById("band-nav")' "$SCREEN/app.js")" "1"
check "S5 끝난 런의 띠가 갱신 멈춤을 말한다" "$(hits '연결됨 · 갱신 멈춤' "$SCREEN/app.js")" "1"
check "S5 결과 줄의 원장 시각을 표시 시각으로 바꾼다" "$(hits 's.result.line.replace(' "$SCREEN/app.js")" "1"
check "S5 app.js 에 사용량 한도 문자열이 남지 않는다" "$(hits '사용량 한도' "$SCREEN/app.js")" "0"

# ---------------------------------------------------------------------------
# S5b — the in-sentence link: `.tlink` is inline with no touch height, the
# screen list and the canvas link inside it use existing tokens and keywords
# only, and every new-tab link drops the opener.
# ---------------------------------------------------------------------------
rule_of() {
  # rule_of <selector> — the declarations of the one rule whose line starts with it.
  pyq -c 'import sys
sel=sys.argv[1]+" {"
rows=[l for l in open(sys.argv[2],encoding="utf-8") if l.startswith(sel)]
print(rows[0][len(sel):].rsplit("}",1)[0].strip() if len(rows)==1 else "규칙 %d개" % len(rows))' "$1" "$SCREEN/app.css"
}
TL=$(rule_of .tlink)
check "S5b .tlink 가 인라인이다" "$(case "$TL" in (*"display: inline;"*) printf 예;; (*) printf '아니오 — %s' "$TL";; esac)" "예"
check "S5b .tlink 가 긴 주소를 아무 데서나 접는다" "$(case "$TL" in (*"overflow-wrap: anywhere;"*) printf 예;; (*) printf 아니오;; esac)" "예"
check "S5b .tlink 에 최소 높이가 없다" "$(case "$TL" in (*min-height*) printf 있음;; (*) printf 없음;; esac)" "없음"
for sel in .tlink .scr '.kv .scr .lnk'; do
  check "S5b '$sel' 규칙에 숫자 길이 리터럴이 없다" \
    "$(rule_of "$sel" | pyq -c 'import re,sys; print(len(re.findall(r"(?<![\w-])\d*\.?\d+(px|rem|em|%|vh|vw)\b", sys.stdin.read())))')" "0"
done
check "S5b 캔버스 링크는 터치 최소 높이를 풀고 인라인이다" "$(rule_of '.kv .scr .lnk')" "display: inline; min-height: auto;"
check "S5b app.js 의 새 탭 링크가 opener 를 끊는다" \
  "$(pyq -c 'import sys
t=open(sys.argv[1],encoding="utf-8").read()
print("예" if t.count("target: \"_blank\"") == t.count("rel: \"noopener noreferrer\"") > 0 else "아니오")' "$SCREEN/app.js")" "예"

# ---------------------------------------------------------------------------
# S6 — a poll must not take away what the reader is on. The real app.js runs
# under node against a small DOM stand-in and a server whose ETag moves on every
# poll, the way `generated_at` and `elapsed_s` move it in production. Timers are
# fired by hand, so each case is one poll. A redraw is proved by the identity of
# the first node under #app, so "still open" cannot pass because nothing redrew.
# ---------------------------------------------------------------------------
cat >"$WORK/redraw.js" <<'JS'
const vm = require("vm"), fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8");

function report(name, got, want) { console.log(name + "\t" + got + "\t" + want); }

class N {
  constructor(tag, doc) {
    this.tagName = tag ? tag.toUpperCase() : null;
    this.doc = doc; this.attrs = new Map(); this.children = []; this.parentNode = null;
    this.listeners = {}; this.text = ""; this.hidden = false;
    // The class list reads and writes the class attribute, so a class added
    // through it is what className and querySelector see.
    const words = () => this.className.split(" ").filter(Boolean);
    this.classList = {
      toggle: (k, on) => {
        const s = new Set(words());
        if (on === undefined ? !s.has(k) : on) s.add(k); else s.delete(k);
        this.className = Array.from(s).join(" ");
      },
      add: (k) => this.classList.toggle(k, true),
      contains: (k) => words().includes(k),
    };
  }
  get firstChild() { return this.children[0] || null; }
  get nextSibling() {
    if (!this.parentNode) return null;
    const sibs = this.parentNode.children;
    return sibs[sibs.indexOf(this) + 1] || null;
  }
  get childNodes() { return this.children; }
  get className() { return this.getAttribute("class") || ""; }
  set className(v) { this.setAttribute("class", v); }
  get open() { return this.attrs.has("open"); }
  set open(v) { if (v) this.attrs.set("open", ""); else this.attrs.delete("open"); }
  get textContent() { return this.text + this.children.map((c) => c.textContent).join(""); }
  set textContent(v) { this.children.forEach((c) => { c.parentNode = null; }); this.children = []; this.text = String(v); }
  setAttribute(k, v) { this.attrs.set(k, String(v)); }
  getAttribute(k) { return this.attrs.has(k) ? this.attrs.get(k) : null; }
  hasAttribute(k) { return this.attrs.has(k); }
  removeAttribute(k) { this.attrs.delete(k); }
  addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); }
  fire(t, e) { (this.listeners[t] || []).forEach((f) => f(Object.assign({ target: this }, e))); }
  appendChild(c) {
    if (c.tagName === null && c.fragment) { c.children.slice().forEach((k) => this.appendChild(k)); return c; }
    if (c.parentNode) c.parentNode.children.splice(c.parentNode.children.indexOf(c), 1);
    c.parentNode = this; this.children.push(c);
    return c;
  }
  insertBefore(c, ref) {
    if (!ref) return this.appendChild(c);
    if (c.parentNode) c.parentNode.children.splice(c.parentNode.children.indexOf(c), 1);
    c.parentNode = this; this.children.splice(this.children.indexOf(ref), 0, c);
    return c;
  }
  replaceChildren(...nodes) {
    this.children.forEach((c) => { c.parentNode = null; });
    this.children = []; this.text = "";
    nodes.forEach((n) => { if (n != null) this.appendChild(typeof n === "string" ? this.doc.createTextNode(n) : n); });
  }
  contains(n) { for (; n; n = n.parentNode) if (n === this) return true; return false; }
  focus() {
    // A control inside a closed <details> is not rendered and takes no focus.
    for (let p = this.parentNode; p; p = p.parentNode) {
      if (p.tagName === "DETAILS" && !p.open && this.tagName !== "SUMMARY") return;
    }
    this.doc.focused = this;
  }
  walk(f) { this.children.forEach((c) => { if (c.tagName) f(c); c.walk(f); }); }
  querySelectorAll(sel) {
    const tests = sel.split(",").map((s) => {
      const m = s.trim().match(/^([a-z]+)(?:\[([a-z-]+)\])?$/);
      if (!m) throw new Error("selector not supported: " + s);
      return (n) => n.tagName === m[1].toUpperCase() && (!m[2] || n.hasAttribute(m[2]));
    });
    const out = [];
    this.walk((n) => { if (tests.some((t) => t(n))) out.push(n); });
    return out;
  }
  querySelector(sel) {
    if (sel[0] !== ".") throw new Error("selector not supported: " + sel);
    let hit = null;
    this.walk((n) => { if (!hit && n.className.split(" ").includes(sel.slice(1))) hit = n; });
    return hit;
  }
}

// The tab's sessionStorage over a Map, so two boots handed the same Map share it
// the way a reload shares the tab's storage.
class Store {
  constructor(m) { this.m = m; }
  get length() { return this.m.size; }
  key(i) { const k = Array.from(this.m.keys())[i]; return k === undefined ? null : k; }
  getItem(k) { return this.m.has(k) ? this.m.get(k) : null; }
  setItem(k, v) { this.m.set(k, String(v)); }
  removeItem(k) { this.m.delete(k); }
}

// boot <pathname> <bodyOf> [{ search, hash, store, failWith }]
async function boot(pathname, bodyOf, opts) {
  opts = opts || {};
  const doc = {
    hidden: false, title: "", focused: null,
    createElement: (t) => new N(t, doc),
    createElementNS: (_ns, t) => new N(t, doc),
    createTextNode: (t) => { const n = new N(null, doc); n.text = String(t); return n; },
    createDocumentFragment: () => { const n = new N(null, doc); n.fragment = true; return n; },
    listeners: {},
    addEventListener: (t, f) => { (doc.listeners[t] = doc.listeners[t] || []).push(f); },
    getElementById: (id) => nodes[id] || null,
  };
  const nodes = {};
  ["app", "offline", "conn", "fresh", "version", "band-nav"].forEach((id) => { nodes[id] = new N("div", doc); });
  doc.body = new N("body", doc);
  Object.defineProperty(doc, "activeElement", {
    get: () => (doc.focused && nodes.app.contains(doc.focused) ? doc.focused : doc.body),
  });
  const c = { app: nodes.app, nodes, doc, selection: null, urls: [], signals: [], timer: null, clock: 1800000000000,
    failWith: opts.failWith || 0, followAbort: false };
  // A held request waits on the promise c.hold returns. With c.followAbort the
  // request also rejects when its signal aborts, as a browser's fetch does;
  // without it the abort is ignored and the held answer still arrives late.
  // c.holdBody holds the body the same way: the headers come at once and json()
  // waits, rejecting on abort with c.followAbort as a browser's body read does.
  const abortOf = (signal) => new Promise((_, rej) => {
    const fail = () => rej(Object.assign(new Error("aborted"), { name: "AbortError" }));
    if (signal.aborted) fail(); else signal.addEventListener("abort", fail);
  });
  const waitOn = async (held, signal) => {
    if (!held) return;
    if (c.followAbort && signal) await Promise.race([held, abortOf(signal)]);
    else await held;
  };
  const fetchStub = async (url, fopts) => {
    if (url === "/healthz") return { json: async () => ({ version: "1" }) };
    c.urls.push(url);
    const signal = fopts.signal || null;
    c.signals.push(signal);
    await waitOn(c.hold ? c.hold(url) : null, signal);
    if (c.failWith) return { status: c.failWith, ok: false };
    const body = bodyOf(url), etag = JSON.stringify(body);
    if ((fopts.headers || {})["If-None-Match"] === etag) return { status: 304, ok: false };
    const bodyHeld = c.holdBody ? c.holdBody(url) : null;
    return { status: 200, ok: true, headers: { get: () => etag }, json: async () => { await waitOn(bodyHeld, signal); return body; } };
  };
  const loc = { pathname, search: opts.search || "", hash: opts.hash || "", host: "127.0.0.1:1", reload: () => {} };
  const hist = {
    state: null, scrollRestoration: "auto", replaced: [], pushed: [],
    replaceState(s, _t, u) {
      const x = new URL(u, "http://stub");
      this.state = s; loc.pathname = x.pathname; loc.search = x.search; loc.hash = x.hash;
      this.replaced.push(u);
    },
    pushState(s, _t, u) { this.pushed.push(u); },
  };
  const win = {
    getSelection: () => c.selection,
    scrollY: 0, scrolls: [], listeners: {},
    scrollTo(_x, y) { this.scrolls.push(y); this.scrollY = y; },
    addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); },
    fire(t) { (this.listeners[t] || []).forEach((f) => f({})); },
  };
  c.store = opts.store || new Map();
  c.loc = loc; c.hist = hist; c.win = win;
  const sandbox = {
    document: doc,
    window: win,
    location: loc,
    history: hist,
    sessionStorage: new Store(c.store),
    AbortController,
    URLSearchParams,
    fetch: fetchStub,
    setTimeout: (f) => { c.timer = f; return f; },
    clearTimeout: () => { c.timer = null; },
    now: () => c.clock,
  };
  vm.createContext(sandbox);
  vm.runInContext("Date.now = function () { return now(); };", sandbox);
  c.settle = async () => { for (let i = 0; i < 8; i++) await new Promise((r) => setImmediate(r)); };
  c.poll = async () => { const f = c.timer; c.timer = null; c.clock += 5000; if (f) f(); await c.settle(); };
  c.details = (text) => c.app.querySelectorAll("details").find((d) => d.textContent.includes(text));
  c.link = (href) => c.app.querySelectorAll("a").find((a) => a.getAttribute("href") === href);
  c.select = () => c.app.querySelectorAll("select")[0];
  c.fresh = () => nodes.fresh.textContent;
  vm.runInContext(src, sandbox);
  await c.settle();
  return c;
}

async function listCases() {
  let gen = 1;
  const run = (id, day) => ({
    id, goal: "목표 " + id, attention: "ended", state: "종단", ended_day: day, elapsed_s: 60,
    ended_at: 1793700000, base: "/a", seg: {}, cost_usd: 1, result: { "class": "종료 조건 성립" }, waiting: [], prs: [],
  });
  const c = await boot("/", () => ({
    tz_offset_s: 32400, tz_label: "KST", generated_at: 1793700000 + gen, today: "2026-11-04",
    runs: [run("today-run", "2026-11-04"), run("old-run", "2026-11-01")],
    totals: {}, bases: ["/a", "/b"], hidden: 0, hidden_experiment: 0,
  }));
  const OLD = "2026-11-01", TODAY = "2026-11-04", root = () => c.app.firstChild;

  report("접힌 옛 날짜 묶음이 처음엔 닫혀 있다", c.details(OLD).open, false);
  report("오늘 묶음이 처음엔 열려 있다", c.details(TODAY).open, true);

  c.details(OLD).open = true;
  c.details(TODAY).open = false;
  let before = root();
  gen++; await c.poll();
  report("다음 폴링이 화면을 다시 만든다", root() !== before, true);
  report("연 옛 날짜 묶음이 폴링 뒤에도 열려 있다", c.details(OLD).open, true);
  report("닫은 오늘 묶음이 폴링 뒤에도 닫혀 있다", c.details(TODAY).open, false);

  c.details(OLD).open = false;
  gen++; await c.poll();
  report("다시 닫은 묶음이 폴링 뒤에도 닫혀 있다", c.details(OLD).open, false);

  c.details(OLD).open = true;
  const link = c.link("/run/old-run");
  link.focus();
  report("열린 묶음 안의 링크가 포커스를 받는다", c.doc.activeElement === link, true);
  gen++; await c.poll();
  report("포커스가 새로 만든 같은 행 링크로 옮겨 간다", c.doc.activeElement === c.link("/run/old-run") && c.doc.activeElement !== link, true);

  const summary = c.details(OLD).querySelectorAll("summary")[0];
  summary.focus();
  gen++; await c.poll();
  report("포커스가 새로 만든 같은 묶음의 머리로 옮겨 간다", c.doc.activeElement === c.details(OLD).querySelectorAll("summary")[0] && c.doc.activeElement !== summary, true);

  c.select().focus();
  c.select().fire("mousedown");
  before = root();
  const freshBefore = c.fresh();
  gen++; await c.poll();
  report("누른 레포 선택이 있으면 폴링이 다시 만들지 않는다", root() === before, true);
  report("미루는 동안 마지막 갱신 시각이 움직이지 않는다", c.fresh() === freshBefore, true);
  report("미루는 동안 띠가 갱신 미룸을 말한다", c.nodes.conn.textContent.includes("갱신 미룸"), true);
  const urls = c.urls.length;
  c.select().value = "/b";
  c.select().fire("change");
  await c.settle();
  report("레포를 고르면 곧바로 새 목록을 읽는다", c.urls.slice(urls).some((u) => u.includes("base=%2Fb")), true);
  report("레포를 고르면 곧바로 다시 그린다", root() !== before, true);
  report("다시 그린 뒤 포커스가 레포 선택에 남는다", c.doc.activeElement === c.select(), true);
  before = root();
  gen++; await c.poll();
  report("고른 뒤 포커스만 남은 레포 선택은 갱신을 막지 않는다", root() !== before, true);

  c.select().fire("mousedown");
  c.select().fire("blur");
  before = root();
  gen++; await c.poll();
  report("포커스가 떠난 레포 선택은 갱신을 막지 않는다", root() !== before, true);

  c.select().fire("mousedown");
  before = root();
  gen++; await c.poll();
  report("값을 바꾸지 않고 닫은 레포 선택도 처음에는 미룬다", root() === before, true);
  for (let i = 0; i < 3; i++) { gen++; await c.poll(); }
  report("값을 바꾸지 않고 닫은 레포 선택이 목록을 계속 막지 않는다", root() !== before, true);
  report("막힘이 풀리면 띠가 주기 갱신을 말한다", c.nodes.conn.textContent.includes("초마다 갱신"), true);

  c.select().fire("keydown", { key: "ArrowDown" });
  c.select().fire("keydown", { key: "Escape" });
  before = root();
  gen++; await c.poll();
  report("Escape 로 닫은 레포 선택은 갱신을 막지 않는다", root() !== before, true);

  c.selection = { isCollapsed: false, anchorNode: c.nodes.offline, focusNode: c.link("/run/old-run") };
  before = root();
  gen++; await c.poll();
  report("화면 밖에서 시작해 안으로 끈 선택도 다시 만들지 않는다", root() === before, true);
  c.selection = null;

  c.selection = { isCollapsed: false, anchorNode: c.link("/run/old-run") };
  c.failWith = 500;
  await c.poll();
  report("선택 중의 일시적 서버 오류는 화면을 덮지 않는다", c.app.querySelectorAll("button").length > 1 && c.details(OLD) !== undefined, true);
  c.selection = null;
  await c.poll();
  report("선택이 풀려도 받은 뒤의 서버 오류는 목록을 남기고 안내 줄에 보인다",
    c.details(OLD) !== undefined && c.nodes.offline.hidden === false && c.nodes.offline.textContent.includes("500"), true);
  c.failWith = 0;
  gen++; await c.poll();
  report("오류가 지나가면 펼친 묶음이 그대로 열려 있다", c.details(OLD).open, true);

  c.selection = { isCollapsed: false, anchorNode: c.link("/run/old-run") };
  before = root();
  gen++; await c.poll();
  report("화면 안의 선택이 살아 있으면 다시 만들지 않는다", root() === before, true);
  c.selection = null;
  await c.poll();
  report("선택이 풀리면 304 응답에도 밀린 화면을 그린다", root() !== before, true);

  c.selection = { isCollapsed: false, anchorNode: c.nodes.offline };
  before = root();
  gen++; await c.poll();
  report("화면 밖의 선택은 갱신을 막지 않는다", root() !== before, true);

  // A copy chip leaves its selection in place, so this selection is never cleared.
  c.selection = { isCollapsed: false, anchorNode: c.link("/run/old-run") };
  before = root();
  gen++;
  for (let i = 0; i < 3; i++) await c.poll();
  report("남아 있는 선택은 제한 안에서는 다시 만들지 않는다", root() === before, true);
  report("선택으로 미루는 동안 띠가 곧 이어진다고 말한다", c.nodes.conn.textContent.includes("갱신 미룸 — 곧 이어집니다"), true);
  await c.poll();
  report("남아 있는 선택도 제한이 지나면 밀린 화면을 그린다", root() !== before, true);
  report("제한이 지나 그린 뒤 띠가 주기 갱신을 말한다", c.nodes.conn.textContent.includes("초마다 갱신"), true);

  c.selection = { isCollapsed: false, anchorNode: c.link("/run/old-run") };
  before = root();
  gen++; await c.poll();
  report("제한이 지나 그린 뒤 새로 만든 선택은 다시 미룬다", root() === before, true);
  c.selection = null;
  await c.poll();

  // A second chip copied just before the first selection's limit runs out.
  c.selection = { isCollapsed: false, anchorNode: c.link("/run/old-run") };
  before = root();
  gen++;
  for (let i = 0; i < 3; i++) await c.poll();
  c.selection = { isCollapsed: false, anchorNode: c.link("/run/today-run") };
  await c.poll();
  report("제한 직전에 다른 글자를 고르면 그 선택을 지우지 않는다", root() === before, true);
  for (let i = 0; i < 2; i++) await c.poll();
  report("다른 글자의 선택도 제한 안에서는 다시 만들지 않는다", root() === before, true);
  await c.poll();
  report("다른 글자의 선택도 제한이 지나면 밀린 화면을 그린다", root() !== before, true);
  c.selection = null;
  await c.poll();

  // Copy, leave the tab to answer in a terminal, come back.
  c.selection = { isCollapsed: false, anchorNode: c.link("/run/old-run") };
  before = root();
  c.doc.hidden = true;
  c.doc.listeners.visibilitychange.forEach((f) => f());
  gen++;
  c.clock += 5000;
  c.doc.hidden = false;
  c.doc.listeners.visibilitychange.forEach((f) => f());
  await c.settle();
  report("탭을 떠났다 돌아오면 남은 선택이 있어도 곧바로 그린다", root() !== before, true);
  c.selection = null;
}

async function endedHoldCases() {
  let gen = 1, state = "진행중";
  const c = await boot("/run/r2", () => ({
    tz_offset_s: 32400,
    summary: { id: "r2", state, attention: "watch", started_at: 1793700000, elapsed_s: gen, prs: [], notes: [] },
    judgments: { items: [], by_class: {} }, waiting: [], steps: [], timeline: [], shifts: [],
    clauses: [], reviews: [], segments: [], links: {}, cost: {},
  }));
  const before = c.app.firstChild;
  c.selection = { isCollapsed: false, anchorNode: before };
  state = "종단"; gen++;
  for (let i = 0; i < 3; i++) await c.poll();
  report("끝난 런도 남아 있는 선택의 제한 안에서는 다시 만들지 않는다", c.app.firstChild === before, true);
  report("끝난 런을 그리기 전에는 폴링을 이어 간다", c.timer !== null, true);
  await c.poll();
  report("남아 있는 선택의 제한이 지나면 끝난 런을 그린다", c.app.firstChild !== before, true);
  report("남아 있는 선택의 제한이 지나면 끝난 런의 폴링이 멈춘다", c.timer === null, true);
}

async function detailCases() {
  let gen = 1, state = "진행중";
  const j = (name) => ({ at: 1793700000, source: "판단", "결정": name, "세그먼트": "A", "근거": "근거 " + name });
  let items = [j("결정A"), j("결정B")];
  const c = await boot("/run/r1", () => ({
    tz_offset_s: 32400,
    summary: { id: "r1", state, attention: "watch", started_at: 1793700000, elapsed_s: gen, prs: [], notes: [] },
    judgments: { items, by_class: {} }, waiting: [], steps: [], timeline: [], shifts: [],
    clauses: [], reviews: [], segments: [], links: {}, cost: {},
  }));
  const root = () => c.app.firstChild;

  report("근거 행이 처음엔 닫혀 있다", c.details("결정A").open, false);
  c.details("결정A").open = true;
  let before = root();
  items = [j("결정0")].concat(items);
  gen++; await c.poll();
  report("상세 폴링이 화면을 다시 만든다", root() !== before, true);
  report("펼친 근거 행이 폴링 뒤에도 열려 있다", c.details("결정A").open, true);
  report("앞에 끼어든 새 판단 행은 닫혀 있다", c.details("결정0").open, false);
  report("펼치지 않은 근거 행은 닫혀 있다", c.details("결정B").open, false);

  const auto = (id) => ({ at: 1793700000, source: "자동 해소", "결정": "같은 답", "해소 승인": id });
  items = items.concat([auto("A-1"), auto("A-2")]);
  gen++; await c.poll();
  c.details("A-2").open = true;
  items = items.filter((it) => it["해소 승인"] !== "A-1");
  gen++; await c.poll();
  report("앞의 같은 문면 행이 빠져도 펼친 행이 그대로 열려 있다", c.details("A-2").open, true);

  c.selection = { isCollapsed: false, anchorNode: c.details("결정A") };
  before = root();
  state = "종단"; gen++; await c.poll();
  report("끝난 런의 응답도 선택 중에는 다시 만들지 않는다", root() === before, true);
  report("그리지 못한 끝난 런은 폴링을 멈추지 않는다", c.timer !== null, true);
  c.selection = null;
  await c.poll();
  report("선택이 풀리면 끝난 런의 화면을 그린다", root() !== before, true);
  report("끝난 런을 그린 뒤 폴링이 멈춘다", c.timer === null, true);
  report("끝난 런을 그린 뒤 띠가 갱신 멈춤을 말한다", c.nodes.conn.textContent.includes("갱신 멈춤"), true);
}

// An ended row's segment summary names 완료 with no merge only when there is one.
async function segSummaryCases() {
  const run = (id, seg) => ({
    id, goal: "목표 " + id, attention: "ended", state: "종단", ended_day: "2026-11-04", elapsed_s: 60,
    ended_at: 1793700000, base: "/a", seg, cost_usd: 1, result: { "class": "종료 조건 성립" }, waiting: [], prs: [],
  });
  const c = await boot("/", () => ({
    tz_offset_s: 32400, tz_label: "KST", generated_at: 1793700000, today: "2026-11-04",
    runs: [run("with-done", { total: 2, merged: 1, done: 1, park: 0, open: 0 }),
      run("no-done", { total: 1, merged: 1, done: 0, park: 0, open: 0 })],
    totals: {}, bases: ["/a"], hidden: 0, hidden_experiment: 0,
  }));
  const rowText = (id) => {
    let hit = null;
    c.app.walk((n) => { if (!hit && n.getAttribute && n.getAttribute("id") === "run-" + id) hit = n; });
    return hit ? hit.textContent : "";
  };
  report("머지 없는 완료가 있는 끝난 런은 세 칸 요약이다",
    rowText("with-done").includes("머지 1 · 머지 없이 완료 1 · park 0"), true);
  report("머지 없는 완료가 없는 끝난 런은 두 칸 요약이다",
    rowText("no-done").includes("머지 1 · park 0") && !rowText("no-done").includes("머지 없이 완료"), true);
}

// The detail of a run directory with no ledger-path shows what is left in it.
async function shellDetailCases() {
  const c = await boot("/run/sh1", () => ({
    shell: true, id: "sh1", run_dir: "/state/cc-cmds/run/sh1", reason: "ledger-path 없음",
    started_at: null, last_file_at: 1793700000,
    halts: [{ name: "halt/A#1.md", text: "남은 중단 기록 본문" }], halts_more: 0,
    logs: ["A#1.err"], logs_more: 3, tz_offset_s: 32400, tz_label: "KST",
  }));
  const text = c.app.textContent;
  report("껍데기 상세가 제목을 보인다", text.includes("원장 없이 남은 런 디렉터리"), true);
  report("껍데기 상세가 런 디렉터리 경로를 보인다", text.includes("/state/cc-cmds/run/sh1"), true);
  report("껍데기 상세의 시작 시각이 없으면 기록 없음이다", text.includes("기록 없음"), true);
  report("껍데기 상세가 중단 기록 이름과 본문을 보인다",
    text.includes("halt/A#1.md") && text.includes("남은 중단 기록 본문"), true);
  report("껍데기 상세가 로그 이름과 남은 수를 보인다", text.includes("A#1.err") && text.includes("외 3개"), true);
  report("껍데기 상세에 찾을 수 없다는 문구가 없다", text.includes("찾을 수 없습니다"), false);
  report("껍데기 상세에 런 목록 링크가 있다", !!c.link("/"), true);
}

// The stub follows the read layer: `bases` is gathered after experiment hiding and
// before the base filter, so with experiment runs off an experiment-only repo is
// not listed while a request naming it is still filtered to it.
async function baseFilterCases() {
  let gen = 1, bases = ["/a", "/b"];
  const row = (id, base) => ({
    id, goal: "목표 " + id, attention: "ended", state: "종단", ended_day: "2026-11-04", elapsed_s: 60,
    ended_at: 1793700000, base, seg: {}, cost_usd: 1, result: { "class": "종료 조건 성립" }, waiting: [], prs: [],
  });
  const c = await boot("/", (url) => {
    const q = new URL(url, "http://stub").searchParams, exp = q.get("exp") === "1", base = q.get("base");
    const listed = exp ? bases.concat(["/exp-only"]) : bases;
    const runs = [row("plain-run", "/a"), row("other-run", "/b")].concat(exp ? [row("exp-run", "/exp-only")] : []);
    return {
      tz_offset_s: 32400, tz_label: "KST", generated_at: 1793700000 + gen, today: "2026-11-04",
      runs: runs.filter((r) => listed.includes(r.base) && (!base || r.base === base)), totals: {},
      bases: listed, hidden: 0, hidden_experiment: !exp && (!base || base === "/exp-only") ? 1 : 0,
    };
  });
  const expSwitch = () => c.app.querySelectorAll("button").find((b) => b.getAttribute("data-fk") === "exp");
  const toggleExp = async () => { expSwitch().fire("click"); await c.settle(); };
  const pick = async (base) => { c.select().value = base; c.select().fire("change"); await c.settle(); };
  const lastURL = () => c.urls[c.urls.length - 1];
  const chosen = () => c.select().querySelectorAll("option").filter((o) => o.hasAttribute("selected")).length;
  const root = () => c.app.firstChild;

  await toggleExp();
  await pick("/exp-only");
  report("실험 전용 레포를 고르면 그 레포의 런만 보인다", !!c.link("/run/exp-run") && !c.link("/run/plain-run"), true);

  await toggleExp();
  report("실험을 끄면 목록에서 빠진 레포의 필터를 비운다", lastURL().includes("base=&") && lastURL().endsWith("exp=0"), true);
  report("비운 필터는 표시된 모든 레포와 같은 목록을 그린다", !!c.link("/run/plain-run") && !!c.link("/run/other-run") && chosen() === 0, true);
  gen++; await c.poll();
  report("비운 필터는 다음 폴링에도 모든 레포를 읽는다", lastURL().includes("base=&"), true);

  await toggleExp();
  await pick("/a");
  await toggleExp();
  report("실험을 꺼도 목록에 남은 레포의 필터는 그대로다", lastURL().includes("base=%2Fa") && chosen() === 1 && !c.link("/run/other-run"), true);
  await pick("");

  // The answer to turning experiment runs off arrives after they are back on.
  await toggleExp();
  await pick("/exp-only");
  let release;
  const holdExpOff = (u) => (u.includes("base=%2Fexp-only") && u.endsWith("exp=0") ? new Promise((r) => { release = r; }) : null);
  c.hold = holdExpOff;
  await toggleExp();
  c.hold = null;
  await toggleExp();
  release();
  await c.settle();
  gen++; await c.poll();
  report("늦게 온 옛 응답은 다시 유효해진 필터를 지우지 않는다", lastURL().includes("base=%2Fexp-only") && lastURL().endsWith("exp=1") && !!c.link("/run/exp-run"), true);
  await toggleExp();

  // That late answer is not drawn — a later request replaced it — but its ETag is
  // kept, so turning experiment runs off again asks for the same URL and gets a
  // 304 that still finds the filter missing.
  await toggleExp();
  await pick("/exp-only");
  c.hold = holdExpOff;
  await toggleExp();
  c.hold = null;
  await toggleExp();
  release();
  await c.settle();
  await toggleExp();
  report("늦게 그린 옛 응답과 같은 304 에서도 빠진 레포의 필터를 비운다", lastURL().includes("base=&") && !!c.link("/run/plain-run"), true);

  await pick("/b");
  bases = ["/a", "/c"];
  c.selection = { isCollapsed: false, anchorNode: c.link("/run/other-run") };
  const before = root();
  gen++; await c.poll();
  report("남아 있는 선택 동안에는 빠진 레포의 필터를 비우지 않는다", lastURL().includes("base=%2Fb") && root() === before, true);
  c.selection = null;
  await c.poll();
  report("선택이 풀리면 빠진 레포의 필터를 비운다", lastURL().includes("base=&") && !!c.link("/run/plain-run"), true);
}

// A waiting run hidden for a dead seat sits in the abandoned group under its own
// state, and the hidden count splits the abandoned runs from the seatless ones.
async function seatCases() {
  const gone = (id, state) => ({
    id, goal: "목표 " + id, attention: "dead", hidden: true, state, seat_active: false, last_growth: 1793690000,
    elapsed_s: 60, base: "/a", seg: {}, cost_usd: 1, waiting: [], prs: [],
  });
  const c = await boot("/", (url) => {
    const dead = new URL(url, "http://stub").searchParams.get("dead") === "1";
    return {
      tz_offset_s: 32400, tz_label: "KST", generated_at: 1793700000, today: "2026-11-04",
      runs: dead ? [gone("noseat-run", "승인대기"), gone("gone-run", "버려짐")] : [],
      totals: {}, bases: ["/a"], hidden: dead ? 0 : 3, hidden_no_seat: dead ? 0 : 2, hidden_experiment: 0,
    };
  });
  const byId = (id) => { let hit = null; c.app.walk((n) => { if (!hit && n.getAttribute("id") === id) hit = n; }); return hit; };
  const text = () => c.app.textContent;
  report("숨긴 수 문구가 버려짐과 세션 없음으로 나뉜다", text().includes("숨긴 런 3 — 실험 0 · 버려짐 1 · 세션 없음 2"), true);
  report("빈 목록 안내가 세션 없는 대기 런을 따로 센다", text().includes("버려진 런 1건 · 세션 없는 대기 런 2건이 있습니다."), true);
  c.app.querySelectorAll("button").find((b) => b.getAttribute("data-fk") === "dead").fire("click");
  await c.settle();
  const noSeat = byId("run-noseat-run"), abandoned = byId("run-gone-run");
  report("숨김을 풀면 좌석 없는 대기 런이 버려진 런 묶음에 있다", !!noSeat && byId("g-gone").contains(noSeat), true);
  report("그 행은 제 상태를 표지로 달고 버려짐을 달지 않는다", !!noSeat && noSeat.textContent.includes("승인대기") && !noSeat.textContent.includes("버려짐"), true);
  report("그 행에 활성 세션 없음이 붙는다", !!noSeat && noSeat.textContent.includes("활성 세션 없음"), true);
  report("버려진 행은 버려짐 표지이고 활성 세션 없음이 붙지 않는다", !!abandoned && abandoned.textContent.includes("버려짐") && !abandoned.textContent.includes("활성 세션 없음"), true);
  report("버려진 런 묶음의 부제가 좌석 없는 대기 런을 말한다", text().includes("버려졌거나 활성 세션 없이 기다리는 런"), true);
}

// A run that waits for dispatch on three causes: the list cell names the oldest
// wait's group with its end information, and the detail head counts each group.
async function waitCases() {
  const waits = [
    { kind: "호스트 포화", text: "호스트 포화 대기", reason: "host-saturated", until: null, ref: "A.waiting", since: 1793690000, returned: false,
      host: { ratio_permille: 8823, ncpu: 18, sampled_at: 1793699000, leave_permille: 1500 } },
    { kind: "계정 한도", text: "계정 한도 대기", reason: "group-exhausted", until: 1793710800, host: null, ref: "B.waiting", since: 1793691000, returned: false },
    { kind: "원인 미상", text: "원인 미상 대기", reason: null, until: null, host: null, ref: "C.waiting", since: 1793692000, returned: false },
  ];
  const lc = await boot("/", () => ({
    tz_offset_s: 32400, tz_label: "KST", generated_at: 1793700000, today: "2026-11-04",
    runs: [{ id: "wait-run", goal: "목표 wait-run", attention: "watch", state: "진행중", elapsed_s: 60, last_growth: 1793690000,
      base: "/a", seg: {}, cost_usd: 1, waiting: waits, prs: [] }],
    totals: {}, bases: ["/a"], hidden: 0, hidden_experiment: 0,
  }));
  let row = null;
  lc.app.walk((n) => { if (!row && n.getAttribute("id") === "run-wait-run") row = n; });
  const rowText = row ? row.textContent : "";
  report("목록 칸의 태그가 가장 오래된 대기의 갈래 이름이다", rowText.includes("호스트 포화호스트 포화 대기"), true);
  report("호스트 포화 줄에 부하와 해제 문턱이 붙는다", rowText.includes("호스트 포화 대기 · 부하 8823‰ · 해제 1500‰"), true);
  report("목록 칸의 둘째 줄은 사람 할 일 없음 그대로다", rowText.includes("사람 할 일 없음"), true);

  const dc = await boot("/run/wait-run", () => ({
    tz_offset_s: 32400,
    summary: { id: "wait-run", state: "진행중", attention: "watch", started_at: 1793680000, elapsed_s: 60, prs: [], notes: [] },
    judgments: { items: [], by_class: {} }, waiting: waits, steps: [], timeline: [], shifts: [],
    clauses: [], reviews: [], segments: [], links: {}, cost: {},
  }));
  const text = dc.app.textContent;
  report("상세 머리 요약이 갈래별로 고정 순서로 센다", text.includes("승인 0 · 중단 기록 0 · 계정 한도 1 · 호스트 포화 1 · 원인 미상 1"), true);
  report("상세 대기 항목이 근거 원값을 보인다", text.includes("근거host-saturated") && text.includes("근거group-exhausted"), true);
  report("근거가 없는 대기 항목은 근거 없음을 보인다", text.includes("근거없음"), true);
  report("계정 한도 항목은 리셋 시각을 보인다", text.includes("리셋 시각"), true);
  report("호스트 포화 항목은 부하·코어·해제 문턱·표본 시각을 보인다",
    text.includes("호스트 부하8823‰, 코어 18") && text.includes("해제 문턱1500‰") && text.includes("표본 시각"), true);
}

// S7: the run detail's time band. The label widths are the design's estimate
// table written out again here, not taken from app.js, so a change to the table
// has to be made in both places.
const BAND_OFF = 32400, BAND_GAP = 6;
function bandWidth(s) {
  let em = 0;
  for (const ch of s) {
    const c = ch.codePointAt(0);
    if (c >= 0xac00 && c <= 0xd7a3) em += 1.0;
    else if (ch === ":" || ch === "/" || ch === " ") em += 0.4;
    else em += 0.7;
  }
  return em * 12;
}
const bandPad = (n) => (n < 10 ? "0" : "") + n;
const bandMD = (e) => { const d = new Date((e + BAND_OFF) * 1000); return bandPad(d.getUTCMonth() + 1) + "/" + bandPad(d.getUTCDate()); };

// Draws a run whose band spans t0..t1 and reads the band's top row back.
async function drawBand(t0, t1, ended) {
  const c = await boot("/run/tb", () => ({
    tz_offset_s: BAND_OFF,
    summary: { id: "tb", state: ended ? "종단" : "진행중", attention: "watch", started_at: t0, elapsed_s: t1 - t0,
      ended_at: ended ? t1 : null, prs: [], notes: [] },
    run_start: t0,
    judgments: { items: [], by_class: {} }, waiting: [], steps: [],
    timeline: [{ stage: "A", attempt: 1, kind: "implement", start: t0, end: t1, "class": "정상 완료" }], shifts: [],
    clauses: [], reviews: [], segments: [], links: {}, cost: {},
  }));
  let svg = null;
  c.app.walk((n) => { if (!svg && n.tagName === "SVG" && n.getAttribute("class") === "tb") svg = n; });
  const labels = [], ticks = [];
  let grid = 0;
  if (svg) svg.walk((n) => {
    if (n.tagName === "LINE" && n.getAttribute("class") === "grid") grid++;
    if (n.tagName !== "TEXT" || n.getAttribute("y") !== "16") return;
    const x = Number(n.getAttribute("x")), anchor = n.getAttribute("text-anchor"), text = n.textContent, w = bandWidth(text);
    const box = anchor === "middle" ? [x - w / 2, x + w / 2] : anchor === "end" ? [x - w, x] : [x, x + w];
    labels.push({ text, anchor, a: box[0], b: box[1] });
    if (anchor === "middle") ticks.push(text);
  });
  const end = labels.find((l) => l.anchor === "end");
  let overlaps = 0;
  for (let i = 0; i < labels.length; i++) for (let j = i + 1; j < labels.length; j++) {
    if (labels[i].a < labels[j].b + BAND_GAP && labels[i].b + BAND_GAP > labels[j].a) overlaps++;
  }
  return { labels, ticks, grid, overlaps, end: end ? end.text : null };
}

// Tick times the band places: multiples of step in the display zone, t0 < t < t1.
function bandTicks(t0, t1, step) {
  const out = [];
  for (let t = Math.ceil((t0 + BAND_OFF) / step) * step - BAND_OFF; t < t1; t += step) if (t > t0) out.push(t);
  return out;
}

async function timebandCases() {
  // The ticket's run: KST 11/21 23:13 to 11/23 03:42, three-hour ticks.
  const T0 = Date.UTC(2026, 10, 21, 14, 13) / 1000, T1 = Date.UTC(2026, 10, 22, 18, 42) / 1000;
  const live = await drawBand(T0, T1, false);
  report("티켓 런 위쪽 라벨끼리 6 단위 안으로 붙는 쌍이 없다", live.overlaps, 0);
  report("티켓 런의 11/22 00:00 눈금 라벨이 숨는다", live.ticks.includes("11/22 00:00"), false);
  report("티켓 런의 끝 03:00 눈금 라벨이 숨는다", live.ticks.includes("03:00"), false);
  report("티켓 런의 11/22 03:00 라벨이 날짜를 받아 보인다", live.ticks.includes("11/22 03:00"), true);
  report("티켓 런의 11/23 00:00 라벨이 그대로 보인다", live.ticks.includes("11/23 00:00"), true);
  report("티켓 런의 오른쪽 끝 라벨이 지금 03:42 다", live.end, "지금 03:42");
  report("티켓 런의 눈금선이 10개다", live.grid, 10);
  const done = await drawBand(T0, T1, true);
  report("끝난 티켓 런 위쪽 라벨끼리 6 단위 안으로 붙는 쌍이 없다", done.overlaps, 0);
  report("끝난 티켓 런의 오른쪽 끝 라벨이 종단 03:42 다", done.end, "종단 03:42");

  // Starts and ends one minute either side of a tick, eight steps long.
  const REF = Date.UTC(2026, 10, 1, 15, 0) / 1000;
  for (const step of [900, 3600, 10800, 43200, 86400, 604800]) {
    const tick = Math.ceil((REF + BAND_OFF) / step) * step - BAND_OFF;
    const starts = [["시작 1분 전", tick - 60], ["시작 1분 뒤", tick + 60],
      ["끝 1분 전", tick - 60 - 8 * step], ["끝 1분 뒤", tick + 60 - 8 * step]];
    for (const [name, t0] of starts) for (const ended of [false, true]) {
      const t1 = t0 + 8 * step, r = await drawBand(t0, t1, ended), ts = bandTicks(t0, t1, step), wrong = [];
      if (r.overlaps) wrong.push("겹침 " + r.overlaps);
      if (r.grid !== ts.length) wrong.push("눈금선 " + r.grid + "/" + ts.length);
      const shown = r.labels.map((l) => l.text);
      if (step < 86400) {
        ts.filter((t) => (t + BAND_OFF) % 86400 === 0).forEach((t) => {
          if (!shown.some((s) => s.includes(bandMD(t)))) wrong.push("날짜 " + bandMD(t) + " 없음");
        });
      } else {
        ts.slice(1, -2).forEach((t) => {
          if (!r.ticks.includes(bandMD(t) + " 00:00")) wrong.push(bandMD(t) + " 00:00 숨음");
        });
      }
      report("간격 " + step + "초 " + name + " " + (ended ? "끝난 런" : "진행 중 런"), wrong.join(", ") || "없음", "없음");
    }
  }

  // Live runs that end one minute after midnight, fifteen-minute ticks.
  const MID1 = Date.UTC(2026, 10, 2, 15, 1) / 1000;
  const ten = await drawBand(MID1 - 600, MID1, false);
  report("10분 런의 자정 라벨이 숨는다", ten.ticks.includes("11/03 00:00"), false);
  report("10분 런의 오른쪽 끝 라벨이 날짜를 단다", ten.end, "지금 11/03 00:01");
  report("10분 런 위쪽 라벨끼리 6 단위 안으로 붙는 쌍이 없다", ten.overlaps, 0);
  const three = await drawBand(MID1 - 180, MID1, false);
  report("3분 런의 자정 라벨이 보인다", three.ticks.includes("11/03 00:00"), true);
  report("3분 런의 오른쪽 끝 라벨은 날짜가 없다", three.end, "지금 00:01");
  report("3분 런 위쪽 라벨끼리 6 단위 안으로 붙는 쌍이 없다", three.overlaps, 0);
}

// The list's filters in the address, what the tab keeps for each address, and
// the answers a filter change leaves behind. Each wider period adds a run on an
// older day, and `gen` moves the ETag when a case needs an answer to differ.
function filterStub() {
  const s = { gen: 1 };
  const row = (id, day, base) => ({
    id, goal: "목표 " + id, attention: "ended", state: "종단", ended_day: day, elapsed_s: 60,
    ended_at: 1793700000, base, seg: {}, cost_usd: 1, result: { "class": "종료 조건 성립" }, waiting: [], prs: [],
  });
  s.bodyOf = (url) => {
    const q = new URL(url, "http://stub").searchParams, days = q.get("days"), base = q.get("base");
    const runs = [row("today-run", "2026-11-04", "/a"), row("old-run", "2026-11-01", "/a"), row("b-run", "2026-11-04", "/b")];
    if (days !== "3") runs.push(row("week-run", "2026-10-30", "/a"));
    if (days === "30" || days === "all") runs.push(row("month-run", "2026-10-15", "/a"));
    return {
      tz_offset_s: 32400, tz_label: "KST", generated_at: 1793700000 + s.gen, today: "2026-11-04",
      runs: runs.filter((r) => !base || r.base === base), totals: {}, bases: ["/a", "/b"], hidden: 0, hidden_experiment: 0,
    };
  };
  return s;
}

function detailBody() {
  return {
    tz_offset_s: 32400,
    summary: { id: "r9", state: "진행중", attention: "watch", started_at: 1793700000, elapsed_s: 60, prs: [], notes: [] },
    judgments: { items: [], by_class: {} }, waiting: [], steps: [], timeline: [], shifts: [],
    clauses: [], reviews: [], segments: [], links: {}, cost: {},
  };
}

const pressedOf = (c) => c.app.querySelectorAll("button").filter((b) => b.getAttribute("aria-pressed") === "true").map((b) => b.getAttribute("data-fk")).join(",");
const buttonOf = (c, fk) => c.app.querySelectorAll("button").find((b) => b.getAttribute("data-fk") === fk);
const clickOf = async (c, fk) => { buttonOf(c, fk).fire("click"); await c.settle(); };
const countClass = (c, k) => { let n = 0; c.app.walk((x) => { if (x.classList.contains(k)) n++; }); return n; };
const busyStale = (n) => !!n && n.getAttribute("aria-busy") === "true" && n.classList.contains("is-stale");

async function addressCases() {
  const st = filterStub();
  let c = await boot("/", st.bodyOf, { search: "?days=30&base=%2Fa" });
  report("쿼리 주소로 뜨면 첫 목록 요청이 그 필터다", c.urls[0], "/api/runs?days=30&base=%2Fa&dead=0&exp=0");
  report("쿼리 주소로 뜨면 그 기간 단추가 눌려 있다", pressedOf(c), "days-30");
  report("쿼리 주소로 뜨면 그 레포가 골라져 있다", c.select().querySelectorAll("option").filter((o) => o.hasAttribute("selected")).map((o) => o.getAttribute("value")).join(","), "/a");
  report("정규 주소로 뜨면 주소를 고치지 않는다", c.hist.replaced.length, 0);
  report("목록으로 뜨면 그 주소를 마지막 목록 주소로 둔다", c.store.get("cc-dash.v1.last-list"), "/?days=30&base=%2Fa");

  c = await boot("/", st.bodyOf, { search: "?days=99&dead=yes&zz=1&exp=1&exp=0", hash: "#g-ended" });
  report("잘못된 값으로 뜨면 그 필터의 기본값으로 읽는다", c.urls[0], "/api/runs?days=3&base=&dead=0&exp=1");
  report("잘못된 주소는 정규 주소로 한 번 고쳐진다", JSON.stringify(c.hist.replaced), JSON.stringify(["/?exp=1#g-ended"]));
  report("고친 주소에 해시가 남는다", c.loc.search + c.loc.hash, "?exp=1#g-ended");
  report("잘못된 주소로 떠도 오류 화면이 없다", !c.app.textContent.includes("읽지 못했습니다") && c.nodes.offline.textContent === "" && !!c.link("/run/today-run"), true);
}

async function pendingCases() {
  const st = filterStub();
  const c = await boot("/", st.bodyOf);
  const holds = [];
  c.hold = (u) => new Promise((r) => holds.push({ u, r }));
  const before = c.app.firstChild;
  await clickOf(c, "days-7");
  report("기간을 누르면 주소가 정규 주소로 한 번 바뀐다", JSON.stringify(c.hist.replaced), JSON.stringify(["/?days=7"]));
  report("기간을 눌러도 히스토리 항목을 더하지 않는다", c.hist.pushed.length, 0);
  report("응답 전에 누른 기간 단추가 눌려 있다", pressedOf(c), "days-7");
  report("응답 전에는 화면을 다시 만들지 않는다", c.app.firstChild === before, true);
  report("응답 전에 합계 타일 묶음이 바쁨과 흐림을 단다", busyStale(c.app.querySelector(".kpis")), true);
  report("응답 전에 건수 문구·열 머리·런 묶음이 흐리다",
    busyStale(c.app.querySelector(".shown")) && busyStale(c.app.querySelector(".cols")) && busyStale(c.app.querySelector(".g-ended")), true);
  const cap = c.app.querySelector(".list-pending");
  report("응답 전에 상태 문구가 필터 줄 바로 뒤에 있다",
    !!cap && cap.getAttribute("role") === "status" && c.app.querySelector(".filters").nextSibling === cap &&
    cap.textContent.includes("흐린 숫자는 이전 필터의 것입니다"), true);
  await clickOf(c, "exp");
  report("연달아 누르면 스위치도 곧바로 새 값이다", buttonOf(c, "exp").getAttribute("aria-checked"), "true");
  report("연달아 눌러도 상태 문구는 하나다", countClass(c, "list-pending"), 1);
  report("연달아 누르면 마지막 목록 주소가 새 정규 주소다", c.store.get("cc-dash.v1.last-list"), "/?days=7&exp=1");
  holds[1].r();
  await c.settle();
  report("응답이 오면 바쁨·흐림·상태 문구가 없다",
    countClass(c, "list-pending") === 0 && countClass(c, "is-stale") === 0 && c.app.querySelector(".kpis").getAttribute("aria-busy") === null, true);
  report("응답이 오면 새 필터의 목록이다", !!c.link("/run/week-run") && pressedOf(c) === "days-7", true);
  holds[0].r();
  await c.settle();
  report("밀려난 앞 요청이 뒤늦게 와도 기간이 그대로다", pressedOf(c), "days-7");
}

// Going back to the filter already on screen before the answer comes: the
// answer for that address is a 304, and the busy marks still go away.
async function revertCases() {
  const st = filterStub();
  const c = await boot("/", st.bodyOf);
  const holds = [];
  c.hold = (u) => new Promise((r) => holds.push({ u, r }));
  await clickOf(c, "days-7");
  await clickOf(c, "days-3");
  report("되돌린 기간의 요청이 지금 화면의 주소다", holds[1] && holds[1].u, "/api/runs?days=3&base=&dead=0&exp=0");
  const before = c.app.firstChild;
  holds[1].r();
  await c.settle();
  report("되돌린 필터의 304 응답에도 바쁨·흐림·상태 문구가 없다",
    c.app.firstChild !== before && countClass(c, "list-pending") === 0 && countClass(c, "is-stale") === 0 &&
    c.app.querySelector(".kpis").getAttribute("aria-busy") === null, true);
  report("되돌린 뒤 눌린 단추가 처음 기간이다", pressedOf(c), "days-3");
  const after = c.app.firstChild;
  holds[0].r();
  await c.settle();
  report("끊긴 앞 요청이 뒤늦게 와도 화면이 그대로다", c.app.firstChild === after && pressedOf(c) === "days-3" && !c.link("/run/week-run"), true);
}

async function lateAnswerCases() {
  for (const follow of [false, true]) {
    const st = filterStub();
    const c = await boot("/", st.bodyOf);
    const holds = [];
    c.hold = (u) => new Promise((r) => holds.push({ u, r }));
    c.followAbort = follow;
    const tag = follow ? "끊김을 따르는 대역: " : "끊김을 무시하는 대역: ";
    st.gen++;
    await c.poll();
    const pollSignal = c.signals[c.signals.length - 1];
    await clickOf(c, "days-30");
    report(tag + "필터를 바꾸면 붙잡힌 앞 요청의 신호가 끊긴다", !!pollSignal && pollSignal.aborted, true);
    const before = c.app.firstChild;
    holds[0].r();
    await c.settle();
    report(tag + "옛 필터의 응답은 화면을 다시 만들지 않는다", c.app.firstChild === before, true);
    report(tag + "옛 응답 뒤에도 눌린 단추가 새 기간이고 바쁨이 남는다", pressedOf(c) === "days-30" && busyStale(c.app.querySelector(".kpis")), true);
    report(tag + "끊긴 요청 때문에 연결 끊김 화면이 뜨지 않는다", c.nodes.offline.textContent === "" && !c.nodes.conn.textContent.includes("연결 끊김"), true);
    report(tag + "옛 응답은 다음 폴링을 걸지 않는다", c.timer, null);
    holds[1].r();
    await c.settle();
    report(tag + "새 필터의 응답이 그려진다", c.app.firstChild !== before && !!c.link("/run/month-run") && countClass(c, "is-stale") === 0, true);
  }
}

// A filter change that lands after an answer's headers and before its body:
// the abort rejects the body read, and coming back to that filter within the
// same server tick must read the body again rather than take a 304 with none.
async function bodyAbortCases() {
  const st = filterStub();
  const c = await boot("/", st.bodyOf);
  const holds = [];
  c.followAbort = true;
  c.holdBody = (u) => (u.includes("days=7") ? new Promise((r) => holds.push({ u, r })) : null);
  await clickOf(c, "days-7");
  await clickOf(c, "days-3");
  report("본문을 읽는 중 끊긴 요청은 연결 끊김 화면을 띄우지 않는다", c.nodes.offline.textContent === "" && !c.nodes.conn.textContent.includes("연결 끊김"), true);
  report("본문을 읽는 중 끊긴 뒤 되돌린 기간이 그려진다", pressedOf(c) === "days-3" && countClass(c, "is-stale") === 0, true);
  await clickOf(c, "days-7");
  report("본문 도중 끊긴 주소로 돌아오면 304 가 아니라 본문을 다시 받는다", holds.length, 2);
  holds[1].r();
  await c.settle();
  report("본문 도중 끊긴 주소로 돌아오면 새 필터의 목록을 그리고 바쁨이 없다",
    !!c.link("/run/week-run") && pressedOf(c) === "days-7" && countClass(c, "is-stale") === 0 && countClass(c, "list-pending") === 0, true);
  report("본문 도중 끊긴 주소로 돌아온 응답이 다음 폴링을 건다", typeof c.timer, "function");
}

async function storeCases() {
  const st = filterStub(), store = new Map();
  const a = await boot("/", st.bodyOf, { search: "?days=30", store });
  a.details("2026-11-01").open = true;
  a.win.scrollY = 640;
  a.win.fire("pagehide");
  const saved = JSON.parse(store.get("cc-dash.v1.list:/?days=30") || "null");
  report("떠날 때 그 주소의 항목에 펼침과 스크롤을 쓴다", !!saved && JSON.stringify(saved.flipped) + " " + saved.y, '[["day:2026-11-01",true]] 640');

  const b = await boot("/", st.bodyOf, { search: "?days=30", store });
  report("새로고침 뒤 브라우저 스크롤 복원을 끈다", b.hist.scrollRestoration, "manual");
  report("새로고침 뒤 펼친 묶음이 열려 있다", b.details("2026-11-01").open, true);
  report("새로고침 뒤 기본 열린 묶음은 그대로 열려 있다", b.details("2026-11-04").open, true);
  report("첫 목록을 그린 뒤 저장 위치로 정확히 한 번 옮긴다", JSON.stringify(b.win.scrolls), "[640]");
  st.gen++; await b.poll();
  report("다음 폴링은 스크롤을 다시 옮기지 않는다", JSON.stringify(b.win.scrolls), "[640]");

  const other = await boot("/", st.bodyOf, { search: "?days=7", store });
  report("다른 주소는 그 주소의 항목만 읽는다", other.details("2026-11-01").open === false && other.win.scrolls.length === 0, true);

  // One more address than the cap: the entry written longest ago goes.
  const many = new Map();
  for (let i = 0; i < 20; i++) many.set("cc-dash.v1.list:/?base=r" + i, JSON.stringify({ flipped: [], y: 0, at: 1000 + i }));
  const p = await boot("/", st.bodyOf, { store: many });
  p.win.fire("pagehide");
  const kept = Array.from(many.keys()).filter((k) => k.indexOf("cc-dash.v1.list:") === 0);
  report("목록 항목이 20 개를 넘으면 가장 오래 전에 쓴 것부터 지운다", kept.length + " " + many.has("cc-dash.v1.list:/?base=r0") + " " + many.has("cc-dash.v1.list:/"), "20 false true");

  const broken = new Map([["cc-dash.v1.list:/", "{broken"]]);
  const q = await boot("/", st.bodyOf, { store: broken });
  report("깨진 저장 값은 항목 없음으로 읽고 목록을 그린다", !!q.link("/run/today-run") && q.win.scrolls.length === 0, true);
}

async function backLinkCases() {
  const store = new Map([["cc-dash.v1.last-list", "/?days=30&base=%2Fa"]]);
  const d1 = await boot("/run/r9", detailBody, { store });
  const back = (c) => c.nodes["band-nav"].querySelectorAll("a")[0].getAttribute("href");
  report("상세의 런 목록 링크가 마지막 목록 주소다", back(d1), "/?days=30&base=%2Fa");
  report("상세로 떠도 주소와 마지막 목록 주소를 고치지 않는다",
    d1.hist.replaced.length + " " + store.get("cc-dash.v1.last-list"), "0 /?days=30&base=%2Fa");
  const d2 = await boot("/run/r9", detailBody);
  report("마지막 목록 주소가 없으면 런 목록 링크가 / 다", back(d2), "/");
  const d3 = await boot("/run/r9", detailBody, { store: new Map([["cc-dash.v1.last-list", "//elsewhere/"]]) });
  report("목록 주소 꼴이 아닌 값이면 런 목록 링크가 / 다", back(d3), "/");
  const e1 = await boot("/run/r9", detailBody, { store, failWith: 404 });
  report("상세 오류의 런 목록으로 링크가 마지막 목록 주소다", !!e1.link("/?days=30&base=%2Fa"), true);
  const e2 = await boot("/run/r9", detailBody, { failWith: 404 });
  report("마지막 목록 주소가 없으면 상세 오류의 링크가 / 다", !!e2.link("/"), true);
}

// S8: a running attempt in the run detail and the list's now cell. The detail
// is a running run whose segment A went implement, review, implement and is in
// review again, with one more running attempt whose start is unknown.
const nodesOf = (root, f) => { const out = []; root.walk((n) => { if (f(n)) out.push(n); }); return out; };
const classed = (root, k) => nodesOf(root, (n) => n.classList.contains(k));

function liveDetail(T0, timeline) {
  const liveR1 = { seg: "A", attempt: "4", nth: 2, start: T0 + 3700 };
  return {
    tz_offset_s: 32400,
    summary: { id: "lv", state: "진행중", attention: "watch", started_at: T0, elapsed_s: 7200, prs: [], notes: [],
      now: { stage: "A", kind: "review", attempt: "4", blocked: null } },
    run_start: T0,
    judgments: { items: [], by_class: {} }, waiting: [],
    steps: [
      { id: "I1", skill: "implement", kind: "implement", status: "끝남", attempts: 2, end_class: "정상 완료",
        started: T0, ended: T0 + 3600, usd: 1, segments: [{ id: "A", status: "끝남", attempts: 2, live: null }], live: [] },
      { id: "R1", skill: "review", kind: "review", status: "도는 중", attempts: 1, end_class: null,
        started: T0 + 3700, ended: null, usd: 0.5, segments: [{ id: "A", status: "도는 중", attempts: 1, live: liveR1 }], live: [liveR1] },
    ],
    timeline, shifts: [],
    clauses: [], reviews: [], segments: [{ id: "A", state: "실행중", deps: [], cycles: [] }], links: {}, cost: {},
  };
}

async function liveCases() {
  const T0 = Date.UTC(2026, 10, 20, 0, 0) / 1000;
  const done = (attempt, kind, step, a, b) => ({ stage: "A", attempt, kind, start: T0 + a, end: T0 + b, "class": "정상 완료",
    live: false, seg: "A", step, usd: 0.5, shift: null });
  const running = { stage: "A", attempt: "4", kind: "review", start: T0 + 3700, end: null, "class": null,
    live: true, seg: "A", step: "R1", usd: null, shift: null };
  const unknown = { stage: "S2", attempt: null, kind: "audit", start: null, end: null, "class": null,
    live: true, seg: null, step: null, usd: null, shift: null };
  const c = await boot("/run/lv", () => liveDetail(T0, [done("1", "implement", "I1", 0, 1200),
    done("2", "review", "R1", 1300, 2400), done("3", "implement", "I1", 2500, 3600), running, unknown]));
  const svg = nodesOf(c.app, (n) => n.tagName === "SVG" && n.getAttribute("class") === "tb")[0];
  const rects = svg ? nodesOf(svg, (n) => n.tagName === "RECT") : [];
  const liveBars = rects.filter((n) => n.getAttribute("class") === "b-live");
  const nowLine = svg ? nodesOf(svg, (n) => n.tagName === "LINE" && n.getAttribute("class") === "now")[0] : null;
  report("도는 막대가 하나 그려진다", liveBars.length, 1);
  const bar = liveBars[0];
  report("도는 막대의 오른쪽 끝이 지금 선이다",
    !!bar && !!nowLine && Math.abs(Number(bar.getAttribute("x")) + Number(bar.getAttribute("width")) - Number(nowLine.getAttribute("x1"))) <= 0.1, true);
  const tip = bar ? bar.textContent : "";
  report("도는 막대 툴팁에 도는 중과 통산 시도가 있다", tip.includes("도는 중") && tip.includes("통산 시도"), true);
  const rowNames = svg ? nodesOf(svg, (n) => n.tagName === "TEXT" && n.getAttribute("x") === "8").map((n) => n.textContent) : [];
  report("띠 행 이름에 I1 · A 와 R1 · A 가 있다", rowNames.includes("I1 · A") && rowNames.includes("R1 · A"), true);
  const doneTips = rects.filter((n) => n.getAttribute("class") === "b-ok").map((n) => n.textContent);
  report("끝난 막대 툴팁이 행 이름과 통산 시도로 시작한다", doneTips.length === 3 && doneTips[0].indexOf("I1 · A · 통산 시도 1 · ") === 0, true);
  report("범례에 도는 중 견본이 있다", classed(c.app, "legend").some((n) => n.textContent.includes("도는 중")) && classed(c.app, "live").length === 1, true);
  report("시작을 모르는 도는 시도를 따로 안내한다",
    classed(c.app, "note").some((n) => n.textContent.includes("시작 시각을 모르는 도는 중 시도 1건")), true);
  const table = nodesOf(c.app, (n) => n.tagName === "TABLE" && n.getAttribute("class") === "tbl")[0];
  const r1 = table ? nodesOf(table, (n) => n.tagName === "TR").find((tr) => tr.children[0] && tr.children[0].textContent === "R1") : null;
  const cells = r1 ? r1.children.map((td) => td.textContent) : [];
  report("스텝 표 R1 행의 시도 칸이 회째와 통산을 적는다", /^\d+회째 · 통산 \d+$/.test(cells[3] || ""), true);
  report("스텝 표 R1 행의 끝·종단 부류가 비고 걸린 시간이 째로 끝난다",
    cells[5] === "-" && cells[8] === "-" && /째$/.test(cells[6] || ""), true);
  const segs = nodesOf(c.app, (n) => n.tagName === "TABLE" && n.getAttribute("class") === "segs");
  const segTries = segs.map((t) => nodesOf(t, (n) => n.tagName === "TD").map((td) => td.textContent).pop());
  report("세그먼트 표의 도는 자식 시도 칸이 회째와 통산을 적는다", segTries.includes("2회째 · 통산 4"), true);
  report("스텝 흐름 상자가 도는 스텝의 횟수를 회째로 적는다",
    classed(c.app, "sbox").some((n) => n.textContent.includes("도는 중 · 2회째")), true);
  report("상세 지금 줄에 통산 시도가 있다", classed(c.app, "nowline").some((n) => n.textContent.includes("통산 시도 4")), true);

  const e = await boot("/run/lv", () => liveDetail(T0, [unknown]));
  const box = classed(e.app, "tband")[0];
  report("그릴 시도가 없으면 새 빈 상태 문장과 도는 몫 안내를 함께 둔다",
    !!box && classed(box, "empty-line").some((n) => n.textContent === "그릴 수 있는 시도가 없어 시간 띠를 그리지 않았습니다.") &&
    classed(box, "note").some((n) => n.textContent.includes("시작 시각을 모르는 도는 중 시도 1건")), true);

  const l = await boot("/", () => ({
    tz_offset_s: 32400, tz_label: "KST", generated_at: T0 + 7200, today: "2026-11-20",
    runs: [{ id: "lv", goal: "목표 lv", attention: "watch", state: "진행중", started_at: T0, elapsed_s: 7200, base: "/a",
      seg: {}, cost_usd: 1, waiting: [], prs: [], now: { stage: "A", kind: "review", attempt: "4", blocked: null } }],
    totals: {}, bases: ["/a"], hidden: 0, hidden_experiment: 0,
  }));
  report("목록 지금 칸에 통산 시도가 있다", l.app.textContent.includes("review · 통산 시도 4"), true);
}

const fail = (e) => { console.error(e && e.stack || e); process.exit(1); };
if (process.argv[3] === "timeband") timebandCases().catch(fail);
else if (process.argv[3] === "live") liveCases().catch(fail);
else listCases().then(detailCases).then(endedHoldCases).then(segSummaryCases).then(shellDetailCases).then(baseFilterCases).then(seatCases).then(waitCases)
  .then(addressCases).then(pendingCases).then(revertCases).then(lateAnswerCases).then(bodyAbortCases).then(storeCases).then(backLinkCases).catch(fail);
JS

if command -v node >/dev/null 2>&1; then
  node "$WORK/redraw.js" "$SCREEN/app.js" >"$WORK/redraw.out" 2>"$WORK/redraw.err"
  check "S6 하니스가 끝까지 돈다" "$? $(tail -n 1 "$WORK/redraw.err")" "0 "
  while IFS=$'\t' read -r name got want; do
    check "S6 $name" "$got" "$want"
  done <"$WORK/redraw.out"
elif [ -n "${CI:-}" ]; then
  bad "S6 node" "CI 에 node 가 없어 폴링 시험을 돌릴 수 없다"
else
  printf 'SKIP: S6 — 이 호스트에 node 가 없다\n'
fi

# ---------------------------------------------------------------------------
# S7 — the run detail's time band keeps its edge labels clear of the tick labels.
# The same harness draws runs under node with the `timeband` argument; the label
# boxes come from the design's estimated width table, written out again in the
# harness, and no two labels on the top row may come within 6 units. A hidden
# midnight label's date has to survive on another label where the design keeps it.
# ---------------------------------------------------------------------------
if command -v node >/dev/null 2>&1; then
  node "$WORK/redraw.js" "$SCREEN/app.js" timeband >"$WORK/timeband.out" 2>"$WORK/timeband.err"
  check "S7 하니스가 끝까지 돈다" "$? $(tail -n 1 "$WORK/timeband.err")" "0 "
  while IFS=$'\t' read -r name got want; do
    check "S7 $name" "$got" "$want"
  done <"$WORK/timeband.out"
elif [ -n "${CI:-}" ]; then
  bad "S7 node" "CI 에 node 가 없어 시간 띠 시험을 돌릴 수 없다"
else
  printf 'SKIP: S7 — 이 호스트에 node 가 없다\n'
fi

# ---------------------------------------------------------------------------
# S8 — a running attempt is drawn and named. The same harness, with the `live`
# argument, draws a running run whose segment went implement and review in turn:
# the running bar reaches the now line, the band rows pair step and segment,
# and every attempt number on the page says which count it is.
# ---------------------------------------------------------------------------
if command -v node >/dev/null 2>&1; then
  node "$WORK/redraw.js" "$SCREEN/app.js" live >"$WORK/live.out" 2>"$WORK/live.err"
  check "S8 하니스가 끝까지 돈다" "$? $(tail -n 1 "$WORK/live.err")" "0 "
  while IFS=$'\t' read -r name got want; do
    check "S8 $name" "$got" "$want"
  done <"$WORK/live.out"
elif [ -n "${CI:-}" ]; then
  bad "S8 node" "CI 에 node 가 없어 도는 시도 시험을 돌릴 수 없다"
else
  printf 'SKIP: S8 — 이 호스트에 node 가 없다\n'
fi

printf '\ntest-dashboard-screen: %d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
