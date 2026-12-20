#!/usr/bin/env bash
# lint-bash-portability: self-skip
# The run dashboard's list view in a real headless Chrome: the filters ride in
# the address, the turned date groups and the scroll come back on Back, reload
# and the detail page's "런 목록" link, a filter change shows at once, and an
# answer to a filter already left is never drawn. On a scrolled list and run
# page, losing the server keeps the chip and the notice line in the viewport,
# dims the received values with the time they were received, and refuses links
# into the dashboard and filter changes; a server error after a good answer
# keeps the page up under a yellow notice, a 404 for a run still replaces it,
# and neither the notice appearing nor recovery moves the scroll. One mouse
# press on a path chip of the run page's links section selects the whole chip.
#
# Pages, assets and /healthz come from a real `preview` server over a fixture
# root, the way S4 of test-dashboard-screen.sh starts it. Every /api/runs request
# is intercepted through the DevTools Fetch domain and answered by the node
# driver with a synthetic response per query, so a request can be answered at
# once, held and released later, answered with an error status, or failed as a
# refused connection. The driver talks to Chrome over
# --remote-debugging-pipe; nothing outside node and Chrome is used.
#
# Chrome is looked up as google-chrome, chromium, chromium-browser, chrome on
# PATH, in that order, then at the macOS application path — the same order
# visual-capture.sh uses. With CI set, a missing Chrome or node fails the suite;
# elsewhere it prints one SKIP line and passes.
#
# Chrome runs with the back/forward cache off, so Back always runs the page again
# and goes through the storage restore. Outside fetches go to a closed local
# proxy; the loopback preview server is not proxied.
#
# THE PREVIEW SERVER, CHROME AND THE THROWAWAY PROFILE THIS SUITE MAKES ARE
# REMOVED by the exit trap. The driver stops itself after 180 seconds.
#
# Usage: bash scripts/test-dashboard-browser.sh
#
# Compatibility: bash 3.2 (macOS); BSD and GNU userland alike.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
ORCH="$repo_root/plugins/cc-cmds/orchestrator"
DASH="$ORCH/dashboard.py"
MAC_CHROME='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'

passed=0; failed=0
ok()   { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
bad()  { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
summary() { printf '\ntest-dashboard-browser: %d passed, %d failed\n' "$passed" "$failed"; }

find_chrome() {
  local n
  for n in google-chrome chromium chromium-browser chrome; do
    if command -v "$n" >/dev/null 2>&1; then
      command -v "$n"
      return 0
    fi
  done
  if [ -x "$MAC_CHROME" ]; then
    printf '%s\n' "$MAC_CHROME"
    return 0
  fi
  return 1
}

if ! command -v python3 >/dev/null 2>&1; then
  bad "python3" "python3 를 찾지 못했다 — 미리보기 서버를 띄울 수 없다"
  summary; exit 1
fi
if ! command -v curl >/dev/null 2>&1; then
  bad "curl" "curl 을 찾지 못했다 — 미리보기 서버를 기다릴 수 없다"
  summary; exit 1
fi

CHROME=$(find_chrome) || CHROME=""
missing=""
command -v node >/dev/null 2>&1 || missing="node"
[ -n "$CHROME" ] || missing="${missing:+$missing, }Chrome"
if [ -n "$missing" ]; then
  if [ -n "${CI:-}" ]; then
    bad "도구" "CI 에 $missing 이 없어 브라우저 시험을 돌릴 수 없다"
    summary; exit 1
  fi
  printf 'SKIP: 이 호스트에 %s 이 없다\n' "$missing"
  summary; exit 0
fi

. "$repo_root/scripts/run-fixture.sh"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-dashboard-browser.XXXXXX")
XDG_STATE_HOME="$WORK/state"
export XDG_STATE_HOME
mkdir -p "$XDG_STATE_HOME/cc-cmds/run"
PROFILE="$WORK/profile"
mkdir -p "$PROFILE"

pyq() { PYTHONDONTWRITEBYTECODE=1 python3 "$@"; }

free_port() {
  pyq -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}
cleanup() {
  [ -n "${DRIVER_PID:-}" ] && kill -KILL "$DRIVER_PID" 2>/dev/null
  pkill -KILL -f -- "$PROFILE" 2>/dev/null
  if [ -n "${PREVIEW_PID:-}" ]; then
    kill "$PREVIEW_PID" 2>/dev/null
    wait_pid_gone "$PREVIEW_PID"
  fi
  fx_reap
  rm -rf "$WORK"
}
trap cleanup EXIT

get() {
  # get <port> <path> — status code on stdout.
  curl -s --path-as-is -o /dev/null -w '%{http_code}' --max-time 10 \
    -H 'X-CC-Poll: 1' "http://127.0.0.1:$1$2"
}

fx_mkrun browser-run; fx_ledger_path; fx_segment S1 실행중
PP=$(free_port)
env -u CI -u CC_PIPELINE_SEGMENT -u CC_PIPELINE_STAGE_ID XDG_STATE_HOME="$XDG_STATE_HOME" \
  PYTHONDONTWRITEBYTECODE=1 python3 "$DASH" preview --port "$PP" 2>"$WORK/preview.err" &
PREVIEW_PID=$!
preview_up() { [ "$(get "$PP" /healthz)" = "200" ]; }
wait_until preview_up
check "B preview 가 /healthz 에 답한다" "$(get "$PP" /healthz)" "200"

cat >"$WORK/drive.js" <<'JS'
const { spawn } = require("child_process");
const { StringDecoder } = require("string_decoder");
const [chromePath, origin, profile] = process.argv.slice(2);
const LIMIT_MS = 180000, STEP_MS = 10000;

function report(name, got, want) { console.log(name + "\t" + got + "\t" + want); }
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

// ------------------------------------------------------------ the pipe
const chrome = spawn(chromePath, ["--headless=new", "--disable-gpu", "--no-first-run",
  "--disable-background-networking", "--disable-component-update", "--disable-sync",
  "--proxy-server=127.0.0.1:9", "--disable-features=BackForwardCache", "--window-size=1280,800",
  "--user-data-dir=" + profile, "--remote-debugging-pipe", "about:blank"],
  { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });
const watchdog = setTimeout(() => {
  console.error("상한 " + LIMIT_MS / 1000 + "초를 넘겼다");
  chrome.kill("SIGKILL");
  process.exit(3);
}, LIMIT_MS);
const toChrome = chrome.stdio[3], decoder = new StringDecoder("utf8");
let buf = "", seq = 0;
const waits = new Map(), listeners = [];
chrome.stdio[4].on("data", (d) => {
  buf += decoder.write(d);
  let i;
  while ((i = buf.indexOf("\0")) >= 0) {
    const m = JSON.parse(buf.slice(0, i));
    buf = buf.slice(i + 1);
    if (m.id && waits.has(m.id)) { waits.get(m.id)(m); waits.delete(m.id); }
    else if (m.method) listeners.slice().forEach((f) => f(m));
  }
});
// send resolves with the raw answer, an error included; cmd throws on an error.
function send(method, params, sessionId) {
  const msg = { id: ++seq, method, params: params || {} };
  if (sessionId) msg.sessionId = sessionId;
  toChrome.write(JSON.stringify(msg) + "\0");
  return new Promise((r) => waits.set(msg.id, r));
}
async function cmd(method, params, sessionId) {
  const m = await send(method, params, sessionId);
  if (m.error) throw new Error(method + ": " + m.error.message);
  return m.result;
}

// ------------------------------------------------------- the fake API
const TODAY = "2026-11-04", GEN = 1793700000, BASES = ["/w/alpha", "/w/beta"];
const SPAN = { "3": 3, "7": 7, "30": 30, "all": 40 };
let gen = 0;
function dayKey(i) { return new Date(Date.UTC(2026, 10, 4) - i * 86400000).toISOString().slice(0, 10); }
// Each wider period reaches older days; alpha has three runs a day and beta one,
// so thirty days of alpha are taller than the window.
function runsFor(days, base) {
  const out = [];
  for (let i = 0; i < (SPAN[days] || 0); i++) {
    BASES.forEach((b, bi) => {
      for (let k = 0; k < (bi === 0 ? 3 : 1); k++) {
        const id = b.split("/").pop() + "-" + dayKey(i) + "-" + k;
        out.push({ id, goal: "목표 " + id, attention: "ended", state: "종단", ended_day: dayKey(i), elapsed_s: 600,
          ended_at: GEN - i * 86400, base: b, seg: {}, cost_usd: 1, result: { "class": "종료 조건 성립" }, waiting: [], prs: [] });
      }
    });
  }
  return base ? out.filter((r) => r.base === base) : out;
}
const count = (days, base) => String(runsFor(days, base).length);
// A run whose waiting items carry addresses in every text a halt record shows,
// a visual approval with one published and one unpublished screen and a halt
// to answer, and a visual approval with no canvas. Filler approvals sit
// between the visual approval (oldest) and its halt (newest), so the halt
// starts below the window.
const LINKS_RUN = "links-run", ANSWER = "/r/halt/S2P#2.md", CANVAS = "https://ex.test/canvas/s1";
const NO_CANVAS = "캔버스 아직 없음 — S2P 가 아직 발행하지 않았습니다";
const DESIGN_DOC = "/w/alpha/docs/links-run.md";
function linksBody() {
  const waiting = [
    { kind: "승인", text: "시각 승인 대기", ref: "J-1", since: GEN - 9000, returned: false,
      visual: { segment: "A", screens: [{ id: "s1", url: CANVAS }, { id: "s2", url: null }], missing: null, answer_ref: ANSWER } },
    { kind: "승인", text: "캔버스 없는 시각 승인", ref: "J-2", since: GEN - 8900, returned: false,
      visual: { segment: "A", screens: [], missing: NO_CANVAS, answer_ref: null } },
  ];
  for (let i = 0; i < 20; i++) waiting.push({ kind: "승인", text: "채움 " + i, ref: "F-" + i, since: GEN - 8000 + i, returned: false });
  waiting.push({ kind: "중단 기록", ref: ANSWER, since: GEN - 10, returned: false, skill: "visual-publish-unattended", step: "시각-판정",
    "class": "gate-unanswerable", text: "질문 https://ex.test/q1. 끝\n이어서 (https://ex.test/q2) 그리고",
    recommend: "`재시도` 참고 https://ex.test/r1,", gist: "요지 https://ex.test/g1!",
    options: [{ label: "https://ex.test/label", text: "설명 https://ex.test/o1;" }],
    risk: "리스크 \"https://ex.test/k1\"", recommend_reason: "근거 https://ex.test/n1?" });
  return { tz_offset_s: 32400,
    summary: { id: LINKS_RUN, state: "진행중", attention: "need", started_at: GEN, elapsed_s: 60 + gen, prs: [], notes: [] },
    judgments: { items: [], by_class: {} }, waiting, steps: [], timeline: [], shifts: [],
    clauses: [], reviews: [], segments: [], links: { design_doc: DESIGN_DOC }, cost: {} };
}
function bodyFor(path) {
  const u = new URL(path, "http://x"), m = u.pathname.match(/^\/api\/runs\/(.+)$/);
  gen++;
  if (m && m[1] === LINKS_RUN) return linksBody();
  if (m) {
    // Sixty judgment rows make the run page taller than the window.
    const items = [];
    for (let i = 0; i < 60; i++) {
      items.push({ at: GEN - 3600 + i * 60, source: "판단", "결정": "채택", "세그먼트": "S1", "등급": "1",
        "되돌리는 법": "-", "근거": "근거 " + i, "판단 부류": "시험", "기준": "-", "해소 승인": "-" });
    }
    return { tz_offset_s: 32400,
      summary: { id: decodeURIComponent(m[1]), state: "진행중", attention: "watch", started_at: GEN, elapsed_s: 60 + gen, prs: [], notes: [] },
      judgments: { items, by_class: { "시험": items.length } }, waiting: [], steps: [], timeline: [], shifts: [],
      clauses: [], reviews: [], segments: [], links: {}, cost: {} };
  }
  const q = u.searchParams;
  return { tz_offset_s: 32400, tz_label: "KST", generated_at: GEN + gen, today: TODAY,
    runs: runsFor(q.get("days"), q.get("base")), totals: {}, bases: BASES, hidden: 0, hidden_experiment: 0 };
}

// Every intercepted request is logged; one the fail predicate names is answered
// with the status it returns, or failed as a refused connection when it returns
// "offline"; one the hold predicate names waits in `held` until the driver
// fulfils it. Fulfilling a request the page already aborted answers with an
// error, which is accepted.
const api = { log: [], held: [], hold: null, fail: null };
function failWith(e, how) {
  if (how === "offline") return send("Fetch.failRequest", { requestId: e.requestId, errorReason: "ConnectionRefused" }, e.sessionId);
  return send("Fetch.fulfillRequest", { requestId: e.requestId, responseCode: how,
    responseHeaders: [{ name: "Content-Type", value: "application/json" }, { name: "Cache-Control", value: "no-store" }],
    body: Buffer.from(JSON.stringify({ error: "시험 오류" }), "utf8").toString("base64") }, e.sessionId);
}
function fulfill(e) {
  return send("Fetch.fulfillRequest", { requestId: e.requestId, responseCode: 200,
    responseHeaders: [{ name: "Content-Type", value: "application/json" }, { name: "Cache-Control", value: "no-store" }],
    body: Buffer.from(JSON.stringify(bodyFor(e.path)), "utf8").toString("base64") }, e.sessionId);
}
listeners.push((m) => {
  if (m.method !== "Fetch.requestPaused") return;
  const u = new URL(m.params.request.url), e = { requestId: m.params.requestId, sessionId: m.sessionId, path: u.pathname + u.search };
  api.log.push(e.path);
  const how = api.fail ? api.fail(e.path) : null;
  if (how) failWith(e, how);
  else if (api.hold && api.hold(e.path)) api.held.push(e);
  else fulfill(e);
});
async function releaseAll() {
  api.hold = null;
  const all = api.held.splice(0);
  for (const e of all) await fulfill(e);
}

// ------------------------------------------------------------- the page
async function openPage() {
  const t = await cmd("Target.createTarget", { url: "about:blank" });
  const a = await cmd("Target.attachToTarget", { targetId: t.targetId, flatten: true });
  await cmd("Page.enable", {}, a.sessionId);
  await cmd("Fetch.enable", { patterns: [{ urlPattern: "*/api/runs*", requestStage: "Request" }] }, a.sessionId);
  return a.sessionId;
}
async function ev(s, expr) {
  const r = await cmd("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true }, s);
  if (r.exceptionDetails) throw new Error("평가 실패: " + expr + " — " + JSON.stringify(r.exceptionDetails.exception || r.exceptionDetails.text));
  return r.result.value;
}
// The next load of this page; taken before the act that navigates.
function nextLoad(s, label) {
  return new Promise((res, rej) => {
    const t = setTimeout(() => { done(); rej(new Error("로드 대기 초과: " + label)); }, STEP_MS);
    const f = (m) => { if (m.method === "Page.loadEventFired" && m.sessionId === s) { done(); res(); } };
    const done = () => { clearTimeout(t); const i = listeners.indexOf(f); if (i >= 0) listeners.splice(i, 1); };
    listeners.push(f);
  });
}
async function waitFor(s, expr, ms) {
  const end = Date.now() + (ms || STEP_MS);
  while (Date.now() < end) {
    if (await ev(s, "!!(" + expr + ")")) return true;
    await sleep(50);
  }
  return false;
}
async function waitUntil(pred, ms) {
  const end = Date.now() + (ms || STEP_MS);
  while (Date.now() < end) { if (pred()) return true; await sleep(50); }
  return false;
}
async function go(s, act, label) {
  const load = nextLoad(s, label);
  await act();
  await load;
}
const LIST_DRAWN = "document.querySelector('#app .filters') && !document.querySelector('.list-pending')";
async function listReady(s, label) {
  if (!(await waitFor(s, LIST_DRAWN))) throw new Error("목록 대기 초과: " + label);
}
const click = (s, css) => ev(s, "document.querySelector(" + JSON.stringify(css) + ").click(), 1");
const shown = (s) => ev(s, "(document.querySelector('#app .shown b') || {}).textContent || ''");
const pressed = "Array.from(document.querySelectorAll('#app [aria-pressed=\"true\"]')).map(function (b) { return b.getAttribute('data-fk'); }).join(',')";
const snap = (key) => "JSON.stringify({ search: location.search, pressed: " + pressed +
  ", base: (document.getElementById('repo-sel') || {}).value, open: !!(document.querySelector('details[data-key=\"" + key +
  "\"]') || {}).open, y: Math.round(window.scrollY) })";

async function reproCase(s) {
  await go(s, () => cmd("Page.navigate", { url: origin + "/" }, s), "/");
  await listReady(s, "/");
  const h0 = await ev(s, "history.length");
  await click(s, '[data-fk="days-30"]');
  await waitFor(s, "location.search === '?days=30' && " + LIST_DRAWN);
  await ev(s, "(function () { var x = document.getElementById('repo-sel'); x.value = '/w/alpha'; x.dispatchEvent(new Event('change')); return 1; })()");
  const narrowed = await waitFor(s, "location.search === '?days=30&base=%2Fw%2Falpha' && " + LIST_DRAWN +
    " && document.querySelector('#app .shown b').textContent === '" + count("30", "/w/alpha") + "'");
  report("C1 30일과 레포를 고르면 주소가 그 필터의 정규 주소다", narrowed, true);
  report("C1 필터를 바꾸는 동안 history.length 가 늘지 않는다", await ev(s, "history.length"), h0);

  const KEY = "day:" + dayKey(9);
  await click(s, 'details[data-key="' + KEY + '"] > summary');
  await waitFor(s, "document.querySelector('details[data-key=\"" + KEY + "\"]').open");
  await ev(s, "window.scrollTo(0, 600), 1");
  await sleep(600);
  const before = await ev(s, snap(KEY));
  const b = JSON.parse(before);
  report("C1 상세로 가기 전 상태 — 묶음 열림·스크롤", b.open + " " + (b.y > 0), "true true");

  const toDetail = () => go(s, () => click(s, 'details[data-key="' + KEY + '"] a.row-link'), "상세");
  await toDetail();
  await waitFor(s, "document.querySelector('#band-nav a.back')");
  report("C1 상세의 런 목록 링크가 필터를 실은 목록 주소다",
    await ev(s, "document.querySelector('#band-nav a.back').getAttribute('href')"), "/?days=30&base=%2Fw%2Falpha");

  await go(s, () => ev(s, "history.back(), 1"), "뒤로 가기");
  await listReady(s, "뒤로 가기");
  report("C1 뒤로 가기 뒤 쿼리·기간·레포·펼침·스크롤이 같다", await ev(s, snap(KEY)), before);

  await go(s, () => cmd("Page.reload", {}, s), "새로고침");
  await listReady(s, "새로고침");
  report("C1 새로고침 뒤 쿼리·기간·레포·펼침·스크롤이 같다", await ev(s, snap(KEY)), before);

  await toDetail();
  await waitFor(s, "document.querySelector('#band-nav a.back')");
  await go(s, () => click(s, "#band-nav a.back"), "런 목록 링크");
  await listReady(s, "런 목록 링크");
  report("C1 런 목록 링크로 돌아온 뒤 쿼리·기간·레포·펼침·스크롤이 같다", await ev(s, snap(KEY)), before);
}

async function pendingCase(s) {
  api.hold = (p) => p.indexOf("/api/runs?days=7&") === 0;
  const mark = api.held.length;
  await click(s, '[data-fk="days-7"]');
  report("C2 7일 요청이 붙잡혔다", await waitUntil(() => api.held.length > mark), true);
  report("C2 응답 전 눌림·합계 바쁨·상태 문구", await ev(s, "JSON.stringify({ pressed: document.querySelector('[data-fk=\"days-7\"]').getAttribute('aria-pressed'), " +
    "busy: document.querySelector('#app .kpis').getAttribute('aria-busy'), cap: !!document.querySelector('.list-pending[role=\"status\"]') })"),
    JSON.stringify({ pressed: "true", busy: "true", cap: true }));
  await releaseAll();
  report("C2 응답 뒤 표시가 없어지고 새 건수가 보인다",
    await waitFor(s, LIST_DRAWN + " && !document.querySelector('#app [aria-busy=\"true\"]') && document.querySelector('#app .shown b').textContent === '" +
      count("7", "/w/alpha") + "'"), true);
}

async function lateCase(s) {
  await click(s, '[data-fk="days-3"]');
  await waitFor(s, LIST_DRAWN + " && document.querySelector('#app .shown b').textContent === '" + count("3", "/w/alpha") + "'");
  const is3 = (p) => p.indexOf("/api/runs?days=3&") === 0, is30 = (p) => p.indexOf("/api/runs?days=30&") === 0;
  api.hold = (p) => is3(p) || is30(p);
  report("C3 3일 폴링 요청이 붙잡혔다", await waitUntil(() => api.held.some((e) => is3(e.path)), 8000), true);
  await ev(s, "window.__mark = document.getElementById('app').firstChild, 1");
  await click(s, '[data-fk="days-30"]');
  report("C3 30일 요청도 붙잡혔다", await waitUntil(() => api.held.some((e) => is30(e.path))), true);
  const old = api.held.find((e) => is3(e.path));
  api.held.splice(api.held.indexOf(old), 1);
  await fulfill(old);
  await sleep(700);
  report("C3 늦게 푼 3일 응답이 화면을 다시 만들지 않는다", await ev(s, "document.getElementById('app').firstChild === window.__mark"), true);
  report("C3 눌린 단추가 30일이고 바쁨이 남는다",
    await ev(s, pressed + " === 'days-30' && document.querySelector('#app .kpis').getAttribute('aria-busy') === 'true'"), true);
  await releaseAll();
  report("C3 30일을 풀면 30일 건수가 보인다",
    await waitFor(s, LIST_DRAWN + " && document.querySelector('#app .shown b').textContent === '" + count("30", "/w/alpha") + "'"), true);
}

async function badAddressCase(s) {
  let mark = api.log.length;
  await go(s, () => cmd("Page.navigate", { url: origin + "/?days=99&dead=yes&zz=1" }, s), "잘못된 주소");
  await listReady(s, "잘못된 주소");
  report("잘못된 주소로 열면 쿼리가 빈다", JSON.stringify(await ev(s, "location.search")), '""');
  report("잘못된 주소로 열면 오류 없이 3일 목록이 뜬다",
    await ev(s, pressed + " === 'days-3' && !document.querySelector('#app .err') && document.getElementById('offline').hidden"), true);
  report("잘못된 주소로 열면 첫 API 요청이 days=3 이다",
    api.log.slice(mark).find((p) => p.indexOf("/api/runs?") === 0), "/api/runs?days=3&base=&dead=0&exp=0");

  mark = api.log.length;
  await go(s, () => cmd("Page.navigate", { url: origin + "/?base=%2Fw%2Fgone" }, s), "없는 레포 주소");
  report("응답에 없는 레포의 주소로 열면 쿼리가 비고 모든 레포 목록이 뜬다",
    await waitFor(s, "location.search === '' && " + LIST_DRAWN + " && document.getElementById('repo-sel').value === '' && " +
      "document.querySelector('#app .shown b').textContent === '" + count("3", "") + "'"), true);
}

async function freshTabCase() {
  const s = await openPage();
  await go(s, () => cmd("Page.navigate", { url: origin + "/run/alpha-" + TODAY + "-0" }, s), "새 탭 상세");
  await waitFor(s, "document.querySelector('#band-nav a.back')");
  report("새 탭에서 상세를 바로 열면 런 목록 링크가 / 다",
    await ev(s, "(document.querySelector('#band-nav a.back') || { getAttribute: function () { return null; } }).getAttribute('href')"), "/");
}

// The reading spot: the scroll and the first row, date heading or judgment row
// whose top is below the band and the notice line, with that top.
const SPOT = "JSON.stringify({ y: Math.round(window.scrollY), row: (function () { " +
  "var rows = document.querySelectorAll('#app .row, #app .day > summary, #app details.jrow'); " +
  "for (var i = 0; i < rows.length; i++) { var t = rows[i].getBoundingClientRect().top; if (t >= 100) return i + '@' + Math.round(t); } " +
  "return 'none'; })() })";
const IN_VIEW = "(function () { var o = document.getElementById('offline'); if (o.hidden) return false; " +
  "return [document.getElementById('conn'), o].every(function (n) { var r = n.getBoundingClientRect(); " +
  "return r.height > 0 && r.top >= 0 && r.bottom <= innerHeight; }); })()";
const DIMMED = "parseFloat(getComputedStyle(document.getElementById('app')).opacity) < 1";
const GOT = "/^\\d\\d:\\d\\d:\\d\\d 에 받은 값 · \\d+초 지남$/.test((document.querySelector('#offline .got') || {}).textContent || '')";
const BLOCKED = (text) => "!!document.querySelector('.blocked[role=\"status\"]') && document.querySelector('.blocked').textContent === " + JSON.stringify(text);
const RECOVERED = "document.getElementById('offline').hidden && !document.body.classList.contains('is-offline') && " +
  "!document.body.classList.contains('is-server-error') && !document.querySelector('.blocked') && " +
  "getComputedStyle(document.getElementById('app')).opacity === '1'";

// A scrolled list loses the server, refuses navigation, recovers, then takes a
// server error and recovers again; the reading spot never moves.
async function listOfflineCase() {
  const s = await openPage();
  await go(s, () => cmd("Page.navigate", { url: origin + "/?days=all" }, s), "전체 목록");
  await listReady(s, "전체 목록");
  await ev(s, "window.scrollTo(0, 1000), 1");
  await sleep(400);
  const before = await ev(s, SPOT);
  report("D1 목록이 약 1000px 스크롤됐다", JSON.parse(before).y >= 900, true);

  api.fail = () => "offline";
  report("D1 끊기면 칩이 연결 끊김이 된다", await waitFor(s, "document.getElementById('conn').classList.contains('is-off')"), true);
  report("D1 스크롤된 목록에서 칩과 안내 줄이 뷰포트 안에 있다", await ev(s, IN_VIEW), true);
  report("D6 안내가 나타나도 읽던 자리가 그대로다", await ev(s, SPOT), before);
  report("D2 끊긴 동안 목록이 흐려진다", await ev(s, DIMMED), true);
  report("D2 안내 줄에 받은 시각과 경과 초가 보인다", await ev(s, GOT), true);

  await ev(s, "window.__alive = 1");
  const href = await ev(s, "location.href");
  const logMark = api.log.length;
  await click(s, "#app a.row-link");
  await sleep(500);
  report("D3 끊긴 동안 런 행을 눌러도 이동하지 않는다", await ev(s, "location.href === " + JSON.stringify(href) + " && window.__alive === 1"), true);
  report("D3 런 행을 누르면 막음 안내가 보인다", await ev(s, BLOCKED("서버에 연결할 수 없어 열 수 없습니다")), true);
  report("D3 수식 키 클릭도 막힌다", await ev(s, "!document.querySelector('#app a.row-link').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, ctrlKey: true }))"), true);
  await click(s, '[data-fk="days-7"]');
  await sleep(300);
  report("D3 끊긴 동안 기간 단추를 눌러도 주소·눌림 표시가 그대로다",
    await ev(s, "location.search === '?days=all' && " + pressed + " === 'days-all' && !document.querySelector('.list-pending')"), true);
  report("D3 기간 단추를 누르면 막음 안내가 보인다", await ev(s, BLOCKED("서버에 연결할 수 없어 필터를 바꿀 수 없습니다")), true);
  await ev(s, "(function () { var x = document.getElementById('repo-sel'); x.value = '/w/alpha'; x.dispatchEvent(new Event('change')); return 1; })()");
  await sleep(300);
  report("D3 끊긴 동안 레포를 바꿔도 주소·선택 값이 그대로다",
    await ev(s, "location.search === '?days=all' && document.getElementById('repo-sel').value === ''"), true);
  report("D3 막는 동안 목록 요청이 나가지 않는다", api.log.slice(logMark).some((p) => p.indexOf("days=7") >= 0 || p.indexOf("alpha") >= 0), false);
  report("D3 막는 동안에도 읽던 자리가 그대로다", await ev(s, SPOT), before);

  api.fail = null;
  await click(s, "#offline .retry");
  report("D6 복구되면 안내 줄이 숨고 흐림과 막음 안내가 거둬진다", await waitFor(s, RECOVERED + " && !document.getElementById('conn').classList.contains('is-off')"), true);
  report("D6 복구 뒤 읽던 자리가 그대로다", await ev(s, SPOT), before);

  api.fail = () => 500;
  report("D4 받은 뒤 500 이 오면 칩이 서버 오류가 된다", await waitFor(s, "document.getElementById('conn').classList.contains('is-err')"), true);
  report("D4 500 동안 목록 행이 남고 노랑 안내 줄에 500 이 보인다",
    await ev(s, "document.querySelectorAll('#app .day > summary').length > 0 && document.getElementById('offline').classList.contains('is-server') && " +
      "document.getElementById('offline').textContent.indexOf('500') >= 0 && !document.querySelector('#app .err')"), true);
  report("D4 500 동안 목록이 흐려지고 받은 시각이 보인다", await ev(s, DIMMED + " && " + GOT), true);
  report("D4 500 동안에도 읽던 자리가 그대로다", await ev(s, SPOT), before);
  api.fail = null;
  await click(s, "#offline .retry");
  report("D6 500 에서 복구되면 안내 줄이 숨는다", await waitFor(s, RECOVERED + " && !document.getElementById('conn').classList.contains('is-err')"), true);
  report("D6 500 에서 복구된 뒤 읽던 자리가 그대로다", await ev(s, SPOT), before);
}

// A run page scrolled past the window loses the server, takes a 500, then a 404.
async function detailOfflineCase() {
  const s = await openPage();
  await go(s, () => cmd("Page.navigate", { url: origin + "/run/alpha-" + TODAY + "-0" }, s), "상세");
  report("D1 상세가 그려진다", await waitFor(s, "document.querySelectorAll('#app details.jrow').length === 60"), true);
  report("D1 상세가 뷰포트보다 길다", await ev(s, "document.documentElement.scrollHeight > innerHeight + 1000"), true);
  await ev(s, "window.scrollTo(0, 1500), 1");
  await sleep(300);
  const before = await ev(s, SPOT);

  api.fail = () => "offline";
  report("D1 상세에서 끊기면 칩이 연결 끊김이 된다", await waitFor(s, "document.getElementById('conn').classList.contains('is-off')"), true);
  report("D1 스크롤된 상세에서 칩과 안내 줄이 뷰포트 안에 있다", await ev(s, IN_VIEW), true);
  report("D6 상세에서 안내가 나타나도 읽던 자리가 그대로다", await ev(s, SPOT), before);
  report("D2 끊긴 동안 상세가 흐려지고 받은 시각이 보인다", await ev(s, DIMMED + " && " + GOT), true);
  await ev(s, "window.__alive = 1");
  const href = await ev(s, "location.href");
  await click(s, "#band-nav a.back");
  await sleep(500);
  report("D3 끊긴 동안 런 목록 링크를 눌러도 이동하지 않는다", await ev(s, "location.href === " + JSON.stringify(href) + " && window.__alive === 1"), true);
  report("D3 런 목록 링크를 누르면 막음 안내가 보인다", await ev(s, BLOCKED("서버에 연결할 수 없어 열 수 없습니다")), true);

  api.fail = () => 500;
  report("D4 상세를 받은 뒤 500 이 오면 칩이 서버 오류가 된다", await waitFor(s, "document.getElementById('conn').classList.contains('is-err')"), true);
  report("D4 500 동안 상세 본문이 남고 노랑 안내 줄에 500 이 보인다",
    await ev(s, "document.querySelectorAll('#app details.jrow').length === 60 && document.getElementById('offline').classList.contains('is-server') && " +
      "document.getElementById('offline').textContent.indexOf('500') >= 0 && !document.querySelector('.blocked')"), true);
  report("D4 500 동안에도 상세의 읽던 자리가 그대로다", await ev(s, SPOT), before);

  api.fail = () => 404;
  report("D5 상세를 받은 뒤 404 가 오면 런을 찾을 수 없다는 화면으로 바뀐다",
    await waitFor(s, "document.getElementById('app').textContent.indexOf('이 런을 찾을 수 없습니다') >= 0 && !document.querySelector('#app details.jrow')"), true);
  report("D5 404 화면에서는 안내 줄이 숨고 흐리지 않는다", await ev(s, RECOVERED), true);
  api.fail = null;
}

// Addresses in a waiting item's texts are new-tab links without their trailing
// punctuation; option labels stay copy text; a visual approval links its
// published canvas, marks the unpublished screen, and jumps to its halt.
async function linksCase() {
  const s = await openPage();
  await go(s, () => cmd("Page.navigate", { url: origin + "/run/" + LINKS_RUN }, s), "링크 상세");
  const HALT = ".wait[data-ref=" + JSON.stringify(ANSWER) + "]";
  report("L1 링크 상세가 그려진다", await waitFor(s, "document.querySelector(" + JSON.stringify(HALT + " details") + ")"), true);
  report("L1 중단 기록 문면의 주소가 문면 순서대로 끝 문장부호 없이 링크다",
    await ev(s, "Array.from(document.querySelectorAll(" + JSON.stringify(HALT + " a.tlink") + ")).map(function (a) { return a.getAttribute('href'); }).join(' ')"),
    ["q1", "q2", "r1", "g1", "o1", "k1", "n1"].map((k) => "https://ex.test/" + k).join(" "));
  report("L1 문면 링크는 모두 새 탭에서 opener 없이 열리고 글자가 주소다",
    await ev(s, "Array.from(document.querySelectorAll(" + JSON.stringify(HALT + " a.tlink") + ")).every(function (a) { return a.target === '_blank' && /(^| )noopener( |$)/.test(a.rel) && a.textContent === a.getAttribute('href'); })"), true);
  report("L1 링크로 바꾼 첫 줄·이어지는 줄의 글자는 원래 문면 그대로다",
    await ev(s, "JSON.stringify([document.querySelector(" + JSON.stringify(HALT + " .wtext") + ").textContent, document.querySelector(" + JSON.stringify(HALT + " .wrest") + ").textContent])"),
    JSON.stringify(["질문 https://ex.test/q1. 끝", "이어서 (https://ex.test/q2) 그리고"]));
  report("L1 선택지 라벨은 링크가 아니다",
    await ev(s, "document.querySelectorAll(" + JSON.stringify(HALT + " .copy a") + ").length + ' ' + Array.from(document.querySelectorAll(" + JSON.stringify(HALT + " .copy") + ")).some(function (c) { return c.textContent === 'https://ex.test/label'; })"),
    "0 true");
  const V = ".wait[data-ref=\"J-1\"]";
  report("L2 발행된 화면은 화면 id 를 글자로 한 새 탭 캔버스 링크이고 title 이 주소다",
    await ev(s, "(function () { var a = document.querySelectorAll(" + JSON.stringify(V + " .scr a.lnk") + "); return a.length + ' ' + a[0].textContent + ' ' + a[0].target + ' ' + a[0].title + ' ' + a[0].getAttribute('href') + ' ' + /(^| )noopener( |$)/.test(a[0].rel); })()"),
    "1 s1 _blank " + CANVAS + " " + CANVAS + " true");
  report("L2 발행 전 화면에는 발행 전 글자가 붙는다",
    await ev(s, "Array.from(document.querySelectorAll(" + JSON.stringify(V + " .scr span") + ")).map(function (x) { return x.textContent; }).join('|')"), "s2 — 발행 전");
  report("L2 답할 중단 기록 대상이 처음에는 뷰포트 밖이다",
    await ev(s, "document.querySelector(" + JSON.stringify(HALT) + ").getBoundingClientRect().top >= innerHeight"), true);
  const href = await ev(s, "location.href");
  await ev(s, "document.querySelector(" + JSON.stringify(V + " dd a.tlink") + ").click(), 1");
  await sleep(300);
  report("L2 답할 중단 기록을 누르면 주소는 그대로이고 그 항목이 뷰포트 안으로 온다",
    await ev(s, "(function () { var r = document.querySelector(" + JSON.stringify(HALT) + ").getBoundingClientRect(); return location.href === " + JSON.stringify(href) + " && r.top >= 0 && r.top < innerHeight; })()"), true);
  report("L2 답할 중단 기록 링크의 글자는 기록 파일 이름이다",
    await ev(s, "document.querySelector(" + JSON.stringify(V + " dd a.tlink") + ").textContent"), "S2P#2.md");
  const N = ".wait[data-ref=\"J-2\"]";
  report("L3 캔버스가 없으면 까닭 한 줄이 보이고 캔버스 링크가 없다",
    await ev(s, "document.querySelectorAll(" + JSON.stringify(N + " a.lnk") + ").length + ' ' + Array.from(document.querySelectorAll(" + JSON.stringify(N + " dd .sub") + ")).some(function (x) { return x.textContent === " + JSON.stringify(NO_CANVAS) + "; })"),
    "0 true");

  // One real mouse press on a path chip of the links section selects the whole
  // chip; a scripted element.click() would not touch the selection.
  const CHIP = "dl.links .copy";
  report("L4 링크 섹션에 경로 칩이 있다",
    await ev(s, "(document.querySelector(" + JSON.stringify(CHIP) + ") || {}).textContent || ''"), DESIGN_DOC);
  const at = JSON.parse(await ev(s, "(function () { getSelection().removeAllRanges(); var c = document.querySelector(" + JSON.stringify(CHIP) + "); " +
    "c.scrollIntoView({ block: 'center' }); var r = c.getBoundingClientRect(); return JSON.stringify({ x: r.left + r.width / 2, y: r.top + r.height / 2 }); })()"));
  for (const type of ["mousePressed", "mouseReleased"]) {
    await cmd("Input.dispatchMouseEvent", { type, x: at.x, y: at.y, button: "left", clickCount: 1 }, s);
  }
  report("L4 경로 칩을 한 번 누르면 칩 글자 전체가 선택된다", await ev(s, "getSelection().toString()"), DESIGN_DOC);
}

(async () => {
  const s = await openPage();
  await reproCase(s);
  await pendingCase(s);
  await lateCase(s);
  await badAddressCase(s);
  await freshTabCase();
  await listOfflineCase();
  await detailOfflineCase();
  await linksCase();
  await send("Browser.close");
  clearTimeout(watchdog);
  chrome.kill("SIGKILL");
  process.exit(0);
})().catch((e) => {
  console.error(e && e.stack || e);
  chrome.kill("SIGKILL");
  process.exit(1);
});
JS

node "$WORK/drive.js" "$CHROME" "http://127.0.0.1:$PP" "$PROFILE" >"$WORK/drive.out" 2>"$WORK/drive.err" &
DRIVER_PID=$!
wait "$DRIVER_PID"
rc=$?
DRIVER_PID=""
check "B 드라이버가 끝까지 돈다" "$rc $(tail -n 1 "$WORK/drive.err")" "0 "
while IFS=$'\t' read -r name got want; do
  check "B $name" "$got" "$want"
done <"$WORK/drive.out"

summary
[ "$failed" -eq 0 ]
