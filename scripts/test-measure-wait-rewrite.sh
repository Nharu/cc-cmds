#!/usr/bin/env bash
# Test scripts/measure-wait-rewrite.py against synthetic run directories built
# under a mktemp directory.
#
# Nothing here reads a real run: every call passes `--run-root`, and the
# fixtures are generated below. Pointing the test at real stage logs would fail
# on a machine that has none and pass non-deterministically on one that does.
#
# Every expected value is counted by hand; the comments beside each case give
# the sums. Unless a case says otherwise the first request leaves a context of
# 100,000 tokens, and the request after the wait reads 0 and writes 100,000.

set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
measure="$script_dir/measure-wait-rewrite.py"

failures=0
passed=0

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-measure-wait-rewrite.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# ---- cases -------------------------------------------------------------------
# Prints one PASS:/FAIL: line per assertion and DONE last, so a crash shows up
# as a missing DONE rather than as silence.

cat > "$tmp/cases.py" <<'PY'
import datetime, json, os, re, subprocess, sys

measure, work = sys.argv[1], sys.argv[2]
T0 = datetime.datetime(2027, 1, 1, tzinfo=datetime.timezone.utc)
made = [0]


def stamp(at, ms=True):
    t = T0 + datetime.timedelta(seconds=at)
    return t.strftime("%Y-%m-%dT%H:%M:%S") + (".%03dZ" % (t.microsecond // 1000) if ms else "Z")


class Log(object):
    def __init__(self):
        self.lines = []

    def req(self, mid, at, read=0, write=100000, tools=(), out=0, w1h=0, side=None, model="claude-opus-5-5"):
        usage = {"input_tokens": 2, "cache_read_input_tokens": read, "cache_creation_input_tokens": write,
                 "cache_creation": {"ephemeral_5m_input_tokens": write - w1h, "ephemeral_1h_input_tokens": w1h},
                 "output_tokens": out}
        self.lines.append({"type": "assistant", "parent_tool_use_id": side, "timestamp": stamp(at),
                           "message": {"id": mid, "model": model, "usage": usage,
                                       "content": [{"type": "tool_use", "id": i} for i in tools]}})
        return self

    def result(self, at, *ids, **kw):
        self.lines.append({"type": "user", "parent_tool_use_id": kw.get("side"), "timestamp": stamp(at),
                           "message": {"content": [{"type": "tool_result", "tool_use_id": i} for i in ids]}})
        return self

    def prompt(self, at):
        self.lines.append({"type": "user", "parent_tool_use_id": None, "timestamp": stamp(at),
                           "message": {"content": [{"type": "text", "text": "notice"}]}})
        return self

    def end(self, at, cost, sid="s1", flip=False):
        pairs = [("type", "result"), ("subtype", "success"), ("total_cost_usd", cost),
                 ("session_id", sid), ("written_at", stamp(at))]
        self.lines.append(dict(reversed(pairs) if flip else pairs))
        return self

    def raw(self, text):
        self.lines.append(text)
        return self

    def write(self, path):
        with open(path, "w") as f:
            for o in self.lines:
                f.write((o if isinstance(o, str) else json.dumps(o)) + "\n")


def new_root():
    made[0] += 1
    root = os.path.join(work, "root%d" % made[0])
    os.makedirs(root)
    return root


def row(stage="A", version=1, kind="implement", sid="s1", cls="정상 완료", dispatch=None):
    p = ["- `stage-result`", "세그먼트=A", "스테이지=" + stage]
    if dispatch:
        p.append("파견 id=" + dispatch)
    if kind is not None:
        p.append("종류=" + kind)
    return " | ".join(p + ["실행 버전=%d" % version, "세션 id=" + sid, "종단 부류=" + cls, "prev=0"]) + "\n"


def run_dir(root, run, rows, logs, hook=False, keep=None):
    d = os.path.join(root, run)
    os.makedirs(os.path.join(d, "log"))
    ledger = os.path.join(root, run + ".ledger.md")
    with open(ledger, "w") as f:
        f.write("# ledger\n- `run` | run-id=x\n" + "".join(rows))
    with open(os.path.join(d, "ledger-path"), "w") as f:
        f.write(ledger + "\n")
    for name, log in logs.items():
        log.write(os.path.join(d, "log", name + ".json"))
    for name, lines in (keep or {}).items():
        with open(os.path.join(d, "log", name + ".keepalive.tsv"), "w") as f:
            f.write("".join(x + "\n" for x in lines))
    if hook:
        h = os.path.join(d, "plugin", "cc-cmds", "hooks")
        os.makedirs(h)
        open(os.path.join(h, "stage-cache-keepalive.sh"), "w").close()


def call(root, *args):
    p = subprocess.run([sys.executable, "-I", measure, "--run-root", root, "--from", "20270101", "--to", "20270102"]
                       + list(args), stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    if p.stderr:
        print("FAIL: stderr is empty (%s)" % p.stderr.strip().splitlines()[-1])
    return dict(x.split("=", 1) for x in p.stdout.splitlines()), p.returncode, p.stdout


def one(log, *args, **kw):
    """The values for one run with one implement stage holding this log."""
    root = new_root()
    run_dir(root, "20270101-aaaaaaaa", [row()], {"A#1": log}, keep=kw.get("keep"))
    return call(root, *args)[0]


def check(name, got, want):
    print("%s: %s (got %r, want %r)" % ("PASS" if got == want else "FAIL", name, got, want))


N, OPEN = "재기록 수", "도구 호출 중 재기록 수"


def after(gap, read=0, write=100000):
    return Log().req("a", 0).req("b", gap, read=read, write=write)


# The three thresholds, both sides of each.
check("a gap of 290 seconds is no rewrite", one(after(290))[N], "0")
check("a gap of 291 seconds is one", one(after(291))[N], "1")
check("30000 written tokens are no rewrite", one(after(400, write=30000))[N], "0")
check("30001 written tokens are one", one(after(400, write=30001))[N], "1")
check("a read of 60% is no rewrite", one(after(400, read=60000))[N], "0")
check("a read just below 60% is one", one(after(400, read=59999))[N], "1")
check("the cost is the written tokens at the 5m price", one(after(400))["재기록 비용"], "0.5000")

# What counts as the previous lead record.
v = one(Log().req("a", 0, tools=["t1"]).result(400, "t1").req("b", 500))
check("a long tool call ends the gap at its result", [v[N], v[OPEN], v["도구 호출 중 재기록 비용"]], ["0", "1", "0.5000"])
v = one(Log().req("a", 0, tools=["t1"]).result(100, "t1").req("b", 400))
check("a wait after a tool result is a rewrite", [v[N], v[OPEN]], ["1", "0"])
v = one(Log().req("a", 0, tools=["t1", "t2"]).result(5, "t1").req("b", 400))
check("a call left without a result is counted apart", [v[N], v[OPEN]], ["0", "1"])
v = one(Log().req("a", 0).prompt(399).req("b", 400))
check("an injected prompt does not hide the wait", v[N], "1")
v = one(Log().req("a", 0).req("s", 200, side="t9").result(210, "x", side="t9").req("b", 400))
check("a subagent's lines neither end the gap nor count", v[N], "1")
v = one(Log().req("a", 0, read=100000, write=0).req("s", 400, side="t9").req("b", 401, read=100000, write=10))
check("a subagent's own write is no rewrite", v[N], "0")
v = one(Log().req("a", 0).req("x", 200, read=0, write=0, model="<synthetic>").req("b", 250, read=0))
check("a synthetic message is no request", v[N], "0")
v = one(Log().req("a", 0, tools=["t1"]).result(1, "t1").req("a", 2, tools=["t2"]).result(3, "t2").req("b", 400))
check("lines that share an id are one request", v[N], "1")

# Wait lengths.
log, at = Log().req("r0", 0), 0
for i, gap in enumerate([599, 600, 1799, 1800, 3599, 3600, 9000]):
    at += gap
    log.req("r%d" % (i + 1), at)
v = one(log)
check("rewrites by wait length", [v["재기록 " + k] for k in ("5-10분", "10-30분", "30-60분", "60분 초과")], ["1", "2", "2", "2"])
check("rewrites per stage", v["스테이지당 재기록"], "7.000")

# The reported cost: 2 + (5 - 2) over a resume, then 1 after the count
# restarted; an earlier result line of the same log is not added, and another
# session is taken whole. 2 + 3 + 1 + 4 = 10, and the one rewrite costs 0.5.
root = new_root()
run_dir(root, "20270101-aaaaaaaa",
        [row(version=1), row(version=2), row(version=3), row("B", sid="s2", cls="")],
        {"A#1": after(400).end(401, 0.5).end(402, 2.0), "A#2": after(1).end(2, 5.0, flip=True),
         "A#3": after(1).end(2, 1.0), "B#1": after(1).end(2, 4.0, sid="s2")})
v = call(root)[0]
check("reported cost takes off what an earlier attempt reached", v["보고 비용"], "10.0000")
check("share of the reported cost", v["재기록 몫"], "5.00%")
check("stages and runs", [v["스테이지 수"], v["런 수"]], ["4", "1"])
check("terminal classes", [v["종단 부류 정상 완료"], v["종단 부류 (빈 부류)"]], ["3", "1"])
check("no cost line gives no share", one(after(400))["재기록 몫"], "-")

# Which rows are stages. The last row of one log name wins.
root = new_root()
run_dir(root, "20270101-aaaaaaaa",
        [row("S4", kind=None, dispatch="S4:A:1"), row("S5F", kind=None, dispatch="S5F:A:1"), row("S5", kind=None),
         row("L", kind="lead-fix"), row("R", kind="review"), row("S4", kind="design", version=9),
         row("A", cls="크래시"), row("A", cls="정상 완료")],
        dict((n, after(400)) for n in ("S4:A:1#1", "S5F:A:1#1", "S5#1", "L#1", "R#1", "S4#9", "A#1")))
v = call(root)[0]
check("implement, lead-fix and the driver's S4 and S5F rows", [v["스테이지 수"], v[N], v["건너뜀"]], ["4", "4", "0"])
check("the last row of a log gives the class", [v["종단 부류 정상 완료"], "종단 부류 크래시" in v], ["4", False])

# The window, the excluded runs and the hook filter.
root = new_root()
for run, hook in (("20261231-aaaaaaaa", True), ("20270101-aaaaaaaa", True), ("20270102-bbbbbbbb", False),
                  ("20270103-aaaaaaaa", False), ("20270101-notahex1", True)):
    run_dir(root, run, [row()], {"A#1": after(400)}, hook=hook)
check("the window holds both its ends", call(root)[0]["런 수"], "2")
check("--exclude-run leaves one out", call(root, "--exclude-run", "20270102-bbbbbbbb")[0]["런 수"], "1")
check("--keepalive any", call(root, "--keepalive", "any")[0]["런 수"], "2")
v = call(root, "--keepalive", "present", "--exclude-run", "20270101-aaaaaaaa")
check("--keepalive present", [v[0]["런 수"], v[1]], ["0", 1])
v = call(root, "--keepalive", "absent", "--exclude-run", "20270102-bbbbbbbb")
check("--keepalive absent", [v[0]["런 수"], v[1]], ["0", 1])

# Skipped: one bad line, one line that is no object, one missing log, one
# two-column keepalive line and one run with no ledger path.
root = new_root()
run_dir(root, "20270101-aaaaaaaa", [row(), row("GONE")], {"A#1": after(400).raw("{cut").raw("7")},
        keep={"A#1": ["2027-01-01T00:04:00Z\t깨움"]})
os.makedirs(os.path.join(root, "20270101-bbbbbbbb"))
v = call(root)[0]
check("skipped input is counted and the rest measured", [v["건너뜀"], v[N], v["스테이지 수"]], ["5", "1", "1"])

# Keepalive requests. The first reads all of 100000 and writes 200 (100 of
# them for 1h) with 5 out: (100*5 + 100*8 + 20000 + 100) / 1e6 = 0.0214. The
# second reads nothing: 100000*5/1e6 = 0.5. The third wake has no request
# within the period, and the lines that are no wake count nothing.
wakes = [stamp(x, ms=False) + "\t" + k + "\t1" for x, k in
         ((240, "깨움"), (480, "깨움"), (900, "깨움"), (950, "완료"), (951, "상한"))]
log = Log().req("a", 0).req("b", 240.5, read=100000, write=200, w1h=100, out=5).req("c", 481).req("d", 1140, read=100000)
v = one(log, keep={"A#1": wakes})
check("keepalive requests, cost and hits",
      [v["유지 기록이 있는 런 수"], v["유지 요청 수"], v["유지 요청 비용"], v["유지 요청 읽기 적중 수"]], ["1", "2", "0.5214", "1"])

# The simulation. A wake costs (100000*0.2 + 250*5 + 10*20) / 1e6 = 0.02145.
SIM = ["모의 전 재기록 비용", "모의 뒤 재기록 비용", "모의 깨움 수", "모의 깨움 비용", "모의 절감", "모의 순비용"]


def sim(log):
    v = one(log, "--simulate")
    return [v[k] for k in SIM]


# 600 s is 2 wakes; min(95000, 100000 - 10000) * 4.8 / 1e6 = 0.432 saved.
check("simulation below the cap", sim(after(600, read=10000, write=95000)),
      ["0.4750", "0.0000", "2", "0.0429", "0.4320", "-0.3891"])
check("simulation at the cap", sim(after(7439))[1:5], ["0.0000", "30", "0.6435", "0.4800"])
check("simulation beyond the cap pays and saves nothing", sim(after(7440)),
      ["0.5000", "0.5000", "30", "0.6435", "0.0000", "0.6435"])
check("simulation of a wait of 240 s", sim(after(240))[2], "0")
check("simulation of a wait of 241 s", sim(after(241))[2], "1")
check("simulation of a wait with no rewrite", sim(after(480, read=100000, write=10))[2:5], ["2", "0.0429", "0.0000"])
check("simulation leaves out a turn that had not ended",
      sim(Log().req("a", 0, tools=["t1"]).result(1, "t1").req("b", 600))[1:3], ["0.5000", "0"])
check("no simulation lines without --simulate", [k for k in one(after(400)) if k.startswith("모의")], [])

out = call(root, "--simulate")[2]
check("every line is key=value", [x for x in out.splitlines() if "=" not in x], [])
check("no verdict line", bool(re.search(r"판정|verdict|통과|실패", out)), False)
print("DONE")
PY

done_seen=0
while IFS= read -r line; do
  case "$line" in
    PASS:*) pass "${line#PASS: }" ;;
    FAIL:*) fail "${line#FAIL: }" ;;
    DONE) done_seen=1 ;;
    *) echo "$line" >&2 ;;
  esac
done < <(python3 -I "$tmp/cases.py" "$measure" "$tmp" 2>&1)
if [[ "$done_seen" == "1" ]]; then
  pass "the cases ran to the end"
else
  fail "the cases did not finish"
fi

# ---- exit codes -------------------------------------------------------------

expect_exit() {
  local want=$1 label=$2 ec
  shift 2
  set +e
  python3 -I "$measure" --run-root "$tmp/root1" "$@" >/dev/null 2>&1
  ec=$?
  set -e
  if [[ "$ec" == "$want" ]]; then
    pass "$label exits $want"
  else
    fail "$label should exit $want, got $ec"
  fi
}

expect_exit 0 "one stage in the window" --from 20270101 --to 20270101
expect_exit 1 "no run in the window" --from 20250101 --to 20250131
expect_exit 2 "missing --from" --to 20270101
expect_exit 2 "seven-digit date" --from 2027010 --to 20270101
expect_exit 2 "impossible date" --from 20271332 --to 20271231
expect_exit 2 "--from later than --to" --from 20270102 --to 20270101
expect_exit 2 "a missing run root" --from 20270101 --to 20270101 --run-root "$tmp/no-such"
expect_exit 2 "an unknown --keepalive value" --from 20270101 --to 20270101 --keepalive maybe
expect_exit 2 "an abbreviated option" --from 20270101 --to 20270101 --simul

echo "test-measure-wait-rewrite: $passed passed, $failures failed"

if (( failures > 0 )); then
  exit 1
fi
exit 0
