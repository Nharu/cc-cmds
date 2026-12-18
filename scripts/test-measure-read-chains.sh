#!/usr/bin/env bash
# Test scripts/measure-read-chains.py against a synthetic runs root built under
# a mktemp directory.
#
# Nothing here reads a real home directory: the script takes the runs root as a
# required argument, and the fixture is generated below. Every expected value
# is counted by hand from the small streams the generator writes; the comments
# beside each request give the counts.
#
# Usage: bash scripts/test-measure-read-chains.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
measure="$script_dir/measure-read-chains.py"

failures=0
passed=0

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 — got '$2', want '$3'"; fi; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-measure-read-chains.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# ---- fixture generator -------------------------------------------------------

cat > "$tmp/gen.py" <<'PY'
import datetime, json, os, sys

base = sys.argv[1]
root = os.path.join(base, "runs")
GATE = "/x/plugin/cc-cmds/orchestrator/gate.sh"
T0 = datetime.datetime(2099, 11, 2, tzinfo=datetime.timezone.utc)


def sid(n):
    return "00000000-0000-4000-8000-%012d" % n


def ts(sec):
    return (T0 + datetime.timedelta(seconds=sec)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def exec_(cmd, surface="읽기"):
    return ("Bash", {"command": GATE + " exec --manifest \"$CC_PIPELINE_MANIFEST\" --cutpoint 커밋 "
                     "--surface " + surface + " --snapshot-digest 'h' --rationale 'a b' -- " + cmd})


def snapshot():
    return ("Bash", {"command": GATE + " snapshot --manifest \"$CC_PIPELINE_MANIFEST\" --fields H"})


def read(path, offset=None, limit=None):
    inp = {"file_path": path}
    if offset is not None:
        inp["offset"] = offset
    if limit is not None:
        inp["limit"] = limit
    return ("Read", inp)


def grep(pattern):
    return ("Grep", {"pattern": pattern})


def edit():
    return ("Edit", {"file_path": "/w/x.py", "old_string": "a", "new_string": "b"})


def agent(kind):
    return ("Agent", {"description": "탐색", "prompt": "질문", "subagent_type": kind})


class S(object):
    def __init__(self, session):
        self.sid = session
        self.lines = [{"type": "system", "subtype": "init", "session_id": session}]

    def user(self, text, parent=None, at=None):
        o = {"type": "user", "parent_tool_use_id": parent, "session_id": self.sid,
             "message": {"role": "user", "content": text}}
        if at is not None:
            o["timestamp"] = ts(at)
        self.lines.append(o)

    def req(self, mid, tools=(), parent=None, text=None, at=None, cache=None, creation=None,
            model=None, input_tokens=None):
        # One stream record per content block, all under the same message id,
        # as the real stream writes them. Only the last record carries the
        # final cache read and cache creation values; earlier records carry 1.
        blocks = []
        if text is not None:
            blocks.append({"type": "text", "text": text})
        ids = []
        for k, (name, inp) in enumerate(tools, 1):
            ids.append("tu_%s_%d" % (mid, k))
            blocks.append({"type": "tool_use", "id": ids[-1], "name": name, "input": inp})
        blocks = blocks or [{"type": "text", "text": ""}]
        for n, b in enumerate(blocks):
            msg = {"id": mid, "role": "assistant", "content": [b]}
            last = n == len(blocks) - 1
            if cache is not None:
                msg["usage"] = {"cache_read_input_tokens": cache if last else 1}
            if creation is not None:
                msg.setdefault("usage", {})["cache_creation_input_tokens"] = creation if last else 1
            if input_tokens is not None:
                msg.setdefault("usage", {})["input_tokens"] = input_tokens if last else 1
            if model is not None:
                msg["model"] = model
            o = {"type": "assistant", "parent_tool_use_id": parent, "session_id": self.sid,
                 "message": msg}
            if at is not None:
                o["timestamp"] = ts(at)
            self.lines.append(o)
        return ids

    def result(self, tid, text, at=None, parent=None):
        o = {"type": "user", "parent_tool_use_id": parent, "session_id": self.sid,
             "message": {"role": "user", "content": [
                 {"type": "tool_result", "tool_use_id": tid, "content": [{"type": "text", "text": text}]}]}}
        if at is not None:
            o["timestamp"] = ts(at)
        self.lines.append(o)

    def write(self, path):
        with open(path, "w") as f:
            for o in self.lines:
                f.write(json.dumps(o, ensure_ascii=False) + "\n")


def run(name, started, ledger_rows, logs, plugin=None, ledger=True, under=None, prompts=None):
    d = os.path.join(under or root, name)
    os.makedirs(os.path.join(d, "log"))
    if prompts is not None:
        os.makedirs(os.path.join(d, "dispatch-prompt"))
        for fname, text in prompts:
            open(os.path.join(d, "dispatch-prompt", fname), "w").write(text)
    if started:
        epoch = int(datetime.datetime(*started, tzinfo=datetime.timezone.utc).timestamp())
        open(os.path.join(d, "started-at"), "w").write("%d\n" % epoch)
    if ledger:
        lp = os.path.join(base, name + ".md")
        with open(lp, "w") as f:
            f.write("# 런\n\n")
            for kind, stage, attempt, session in ledger_rows:
                f.write("- `stage-result` | 교대=1 | 세그먼트=- | 스테이지=%s | 종류=%s | 종료 코드=0 | "
                        "실행 버전=%s | 세션 id=%s | 종단 부류=정상 완료 | prev=x\n" % (stage, kind, attempt, session))
        open(os.path.join(d, "ledger-path"), "w").write(lp + "\n")
    if plugin:
        pd = os.path.join(d, "plugin", "cc-cmds", ".claude-plugin")
        os.makedirs(pd)
        json.dump({"name": "cc-cmds", "version": plugin}, open(os.path.join(pd, "plugin.json"), "w"))
    for logname, s in logs:
        s.write(os.path.join(d, "log", logname))


os.makedirs(root)

# Run R1 — 2099-11-02, plugin 3.50.1.
#
# Implement log IM#1: 13 lead requests (m1..m13); m3 carries two calls and m9
# none, so 11 single-call requests and 10 read-only ones.
im = S(sid(1))
# The first user text names /w/zz/q.txt, so m8's path token is known before C2
# and only its line range can make it dependent.
im.user("작업: /w/docs/design.md 를 읽는다 (참고 /w/zz/q.txt)", at=0)
# Chain C1 (m1..m3), broken by the Edit of m4.
t = im.req("m1", [exec_("git grep -n foo")], text="찾는다", at=0, cache=1000)
im.result(t[0], "/w/scripts/a.py:10:foo\n/w/docs/design.md:3:foo\n", at=3600)        # exec wait 1.0h
# A member's records sit inside the chain: they neither break it nor count.
mt = im.req("mm1", [read("/w/member.txt")], parent="toolu_member", at=100, cache=5)
im.result(mt[0], "lib/c.py:286: member only", parent="toolu_member", at=110)
t = im.req("m2", [read("/w/scripts/a.py")], at=3600, cache=1000)                     # dependent on m1 (exact path)
im.result(t[0], "     1\tfoo = 1\n", at=3960)
t = im.req("m3", [read("/w/docs/design.md"),                                          # independent: in the first user text
                  exec_("sed -n 1,5p /w/scripts/a.py")], at=3960, cache=1000)        # dependent on m1
im.result(t[0], "     1\t# design\n", at=4320)
im.result(t[1], "foo = 1\n", at=7200)                                                 # exec wait 0.9h
t = im.req("m4", [("Edit", {"file_path": "/w/x.py", "old_string": "a", "new_string": "b"})], at=7200)
im.result(t[0], "ok", at=7200)
# Chain C2 (m5..m8): m6 <- m5, m7 independent, m8 <- m6 → depth 3, reducible 1.
t = im.req("m5", [exec_("grep -n bar lib")], at=7200, cache=1000)
im.result(t[0], "lib/c.py:5:bar\n")                                                   # no timestamp: untimed
t = im.req("m6", [read("/w/lib/c.py")], at=7200, cache=1000)                          # last two path elements
im.result(t[0], "     1\timport util\n     2\t# see zz/q.txt:286: helper\n", at=7560)
t = im.req("m7", [snapshot()], at=7560, cache=1000)                                   # snapshot keeps the chain
im.result(t[0], "{\"H\":\"hh\"}", at=7920)
# m8: offset without limit is the one-line range 286-286; m6's result carries
# `zz/q.txt:286:` on one line, a marker attached to that file → dependent on m6.
t = im.req("m8", [read("/w/zz/q.txt", offset=286)], at=7920, cache=1000)
im.result(t[0], "   286\tq\n", at=8280)
im.req("m9", text="생각만 한 요청", at=8280)                                            # no call: breaks
t = im.req("m10", [read("/w/x1.txt")], at=8280)                                       # a run of two: no chain
im.result(t[0], "x1", at=8300)
t = im.req("m11", [read("/w/x2.txt")], at=8300)
im.result(t[0], "x2", at=8310)
t = im.req("m12", [exec_("touch /w/f.txt", surface="워크트리쓰기")], at=8310)          # a worktree write breaks
im.result(t[0], "", at=8320)
t = im.req("m13", [read("/w/x3.txt")], at=8320)
im.result(t[0], "x3", at=8330)

# Review log RV#1: one chain of three independent reads, no timestamps, no usage.
rv = S(sid(2))
rv.user("리뷰: 세 파일")
for k in (1, 2, 3):
    t = rv.req("r%d" % k, [read("/w/a%d.txt" % k)])
    rv.result(t[0], "content %d" % k)

un = S(sid(9))
t = un.req("u1", [read("/w/u.txt")])                                                  # unclassified
shift = S(sid(5))
shift.req("s1", [read("/w/s.txt")])                                                   # routing shift: not read
run("20991102-aaaaaaaa", (2099, 11, 2, 12),
    [("implement", "IM", "1", sid(1)), ("review", "RV", "1", sid(2))],
    [("IM#1.json", im), ("RV#1.json", rv), ("X#1.json", un), ("shift-1.json", shift)],
    plugin="3.50.1")

# Run R2 — 2099-10-01, plugin 3.49.0.
im2 = S(sid(3))
im2.req("m1", [read("/w/b.txt")])
run("20991001-bbbbbbbb", (2099, 10, 1), [("implement", "IM", "1", sid(3))], [("IM#1.json", im2)],
    plugin="3.49.0")

# Run R4 — 2099-12-01, no plugin copy.
rv4 = S(sid(4))
rv4.req("r1", [read("/w/c.txt")])
run("20991201-dddddddd", (2099, 12, 1), [("review", "RV", "1", sid(4))], [("RV#1.json", rv4)])

# Run R3 — no ledger-path: skipped as incomplete.
run("20991103-cccccccc", (2099, 11, 3), [], [("IM#1.json", S(sid(6)))], ledger=False)
# A plain file under the root is not a run and is not counted.
open(os.path.join(root, "README"), "w").write("x\n")

# Second runs root `runs-tok`: one run, one implement log TK#1 holding four
# chains for the line range, sub-token and subcommand rules. It sits under its
# own root so the counts asserted on `runs` above stay as they are. Each chain
# is broken from the next by an Edit request. Judged calls, counted by hand:
# T1 4 (t2 three, t3 one), T2 2, T3 4 (v2 three, v3 one), T4 3 (w2 two, w3
# one) = 13; independent ones: T1 2, T2 2, T3 2, T4 2 = 8.
tok_root = os.path.join(base, "runs-tok")
os.makedirs(tok_root)
tk = S(sid(7))
# Every Read path below is in this first user text, so no path token counts
# and only the line ranges decide T1 and T2.
tk.user("파일 /w/r/one.py 와 /w/r/two.py 와 /w/r/three.py 를 본다")
# T1 — line ranges.
t = tk.req("t1", [exec_("git grep -n alpha")])
tk.result(t[0], "/w/r/one.py:286:alpha\n")
t = tk.req("t2", [read("/w/r/one.py", offset=280, limit=20),      # 280-299 holds t1's `r/one.py:286:` on its line → dependent on t1
                  read("/w/r/two.py", offset=280, limit=20),      # t1's marker 286 is attached to one.py, not two.py → independent
                  read("/w/r/three.py")])                         # no offset: path token only, known before → independent
tk.result(t[0], "   280\tq\n")
tk.result(t[1], "   281\tq\n")
tk.result(t[2], "   285\tx\n   286\ty\n")
t = tk.req("t3", [read("/w/r/three.py", offset=286)])             # line head `   286\t` in t2's Read of the same file → dependent on t2
tk.result(t[0], "   286\ty\n")
t = tk.req("e1", [edit()])
tk.result(t[0], "ok")
# T2 — the marker in range is also in a result before the chain.
t = tk.req("u1", [exec_("git grep -n beta")])
tk.result(t[0], "/w/r/one.py:290:beta\n")
t = tk.req("u2", [read("/w/r/one.py", offset=285, limit=10)])     # 285-294: u1's 290 matches, but t1's `r/one.py:286:` came before → independent
tk.result(t[0], "   285\tq\n")
t = tk.req("u3", [snapshot()])                                    # no token → independent
tk.result(t[0], "{}")
t = tk.req("e2", [edit()])
tk.result(t[0], "ok")
# T3 — sub-tokens.
t = tk.req("v1", [exec_("cat /w/s/log.txt")])
tk.result(t[0], "hit Bar9 here\n15728: row\nbaz\n")
t = tk.req("v2", [grep("foo|Bar9|baz"),                            # piece Bar9 first in v1's result → dependent
                  grep("qux|baz"),                                 # only the lowercase piece baz is in v1's result → independent
                  exec_("awk 'NR == 15728' /w/s/data.txt")])       # piece 15728 first in v1's `15728:` → dependent
tk.result(t[0], "x")
tk.result(t[1], "x")
tk.result(t[2], "x")
t = tk.req("v3", [snapshot()])                                    # independent
tk.result(t[0], "{}")
t = tk.req("e3", [edit()])
tk.result(t[0], "ok")
# T4 — git and gh subcommands are not tokens.
t = tk.req("w1", [exec_("git log --oneline -1")])
tk.result(t[0], "worktree list status 1829\n")
t = tk.req("w2", [exec_("git worktree list"),                      # worktree and list are the subcommand → no token → independent
                  exec_("git status --short")])                    # status is the subcommand → independent
tk.result(t[0], "x")
tk.result(t[1], "x")
t = tk.req("w3", [exec_("gh pr view 1829")])                       # 1829 first in w1's result → dependent
tk.result(t[0], "x")
run("20991105-eeeeeeee", (2099, 11, 5), [("implement", "TK", "1", sid(7))], [("TK#1.json", tk)],
    plugin="3.50.1", under=tok_root)

# Third runs root `runs-skill`: one run, three design logs for the bundle helper
# call and the skill read fields. Per log, counted by hand:
# DS#1 chain 4 (d1..d4), skill requests 2 (d1, d3); DS#2 chain 0, skill 0;
# DS#3 chain 3, skill 1. Medians over [4, 0, 3] and [2, 0, 1] are 3 and 1;
# without the zero log they would be 3.5 and 1.5.
skill_root = os.path.join(base, "runs-skill")
os.makedirs(skill_root)
SR = os.path.join(skill_root, "20991106-ffffffff")
HELPER = "/x/plugin/cc-cmds/orchestrator/lead-read-set.sh"
ds1 = S(sid(10))
ds1.user("설계 시작")
t = ds1.req("d1", [read(SR + "/plugin/cc-cmds/skills/design-solo-unattended/SKILL.md")])   # skill read
ds1.result(t[0], "x")
t = ds1.req("d2", [exec_(HELPER + " bundle --lead design-solo-unattended --dispatch 드라이버",
                         surface="트리밖쓰기")])                               # bundle: a read, keeps the chain
ds1.result(t[0], "파견전\t/r/lead-read/DS-1/파견전.md\t3\t100\n")
t = ds1.req("d3", [read(SR + "/lead-read/DS-1/파견전.md"),                   # skill read (phase file)
                   read("/w/plugins/cc-cmds/skills/x/SKILL.md")])          # the target repo's skill file: not one
ds1.result(t[0], "x")
ds1.result(t[1], "x")
t = ds1.req("d4", [read("/w/plugins/cc-cmds/skills/y/SKILL.md")])          # not a skill read
ds1.result(t[0], "x")
t = ds1.req("d5", [exec_(HELPER + " status", surface="트리밖쓰기")])         # not `bundle`: breaks the chain
ds1.result(t[0], "x")
t = ds1.req("d6", [read(SR + "/plugin/cc-cmds/skills/_common/notes.txt")])   # not `.md`: not a skill read
ds1.result(t[0], "x")
ds2 = S(sid(11))
t = ds2.req("d1", [read("/w/a.txt")])
ds2.result(t[0], "x")
ds3 = S(sid(12))
t = ds3.req("e1", [read(SR + "/plugin/cc-cmds/skills/_common/c1.md")])       # skill read
ds3.result(t[0], "x")
for k in (2, 3):
    t = ds3.req("e%d" % k, [read("/w/c%d.md" % k)])                         # outside the run: not one
    ds3.result(t[0], "x")
run("20991106-ffffffff", (2099, 11, 6),
    [("design", "DS", "1", sid(10)), ("design", "DS", "2", sid(11)), ("design", "DS", "3", sid(12))],
    [("DS#1.json", ds1), ("DS#2.json", ds2), ("DS#3.json", ds3)],
    plugin="3.50.1", under=skill_root)

# Fourth runs root `runs-arms`: four runs with one design stage each, split by
# the dispatch prompts into the arms, and the delegate figures. Counted by hand:
#
# Solo run A1, log SO#1 — lead requests a1..a6 (6), one chain a4..a6 (3).
#   a1 calls two Agents: P1 (tu_a1_1, Explore) and P2 (tu_a1_2,
#   general-purpose), at 10s; its last record carries cache 100, creation 10.
#   P1: requests p1m1 (two tool uses), p1m2 (one), p1m3 (none) → 3 requests,
#       3 tool calls, cache 1000+3000+4000 = 8000, creation 500+200+100 = 800;
#       result at 70s → wall 60; the first lead request after it is a3 →
#       next creation 9000; rho 3 / (3 / 2.741) = 2.741.
#   P2: requests p2m1 (one tool use), p2m2 (none) → 2, 1 tool call, cache
#       2000+5000 = 7000, creation 300+50 = 350; result at 50s → wall 40; the
#       first lead request after it is a2 → next creation 7000; rho 5.482.
#   Lead cache 100+200+300 = 600, creation 10+7000+9000 = 16010.
#   Summed read 600+15000 = 15600, creation 16010+1150 = 17160,
#   weighted 0.1*15600 + 1.25*17160 = 23010.
# Discuss run A2, log DI#1 — three reads b1..b3 (one chain of 3), each cache
#   1000 and creation 100: summed read 3000, creation 300, weighted 675.
# Run A3 names no arm, run A4 names both: one read each, `design/미상`.
# Fixed mix (52/55, 3/55): chain pct (52*3 + 3*3) / (52*6 + 3*3) = 165/321 =
# 51.4019%; summed read (52*15600 + 3*3000)/55 = 14912.727; weighted
# (52*23010 + 3*675)/55 = 21791.727; unknown stages 2.
arms_root = os.path.join(base, "runs-arms")
os.makedirs(arms_root)
so = S(sid(20))
so.user("설계 시작", at=0)
p1, p2 = so.req("a1", [agent("Explore"), agent("general-purpose")], at=10, cache=100, creation=10)
so.req("p1m1", [read("/w/d1.txt"), grep("needle")], parent=p1, at=20, cache=1000, creation=500,
       model="claude-haiku-x")
so.result("tu_p1m1_1", "d1", parent=p1, at=21)                         # a delegate's result: not a lead source
so.req("p2m1", [read("/w/d2.txt")], parent=p2, at=25, cache=2000, creation=300, model="claude-sonnet-x")
so.req("p1m2", [read("/w/d3.txt")], parent=p1, at=30, cache=3000, creation=200, model="claude-haiku-x")
so.req("p1m3", text="보고", parent=p1, at=40, cache=4000, creation=100, model="claude-haiku-x")
so.req("p2m2", text="보고", parent=p2, at=45, cache=5000, creation=50, model="claude-sonnet-x")
so.result(p2, "## Q1", at=50)
t = so.req("a2", [read("/w/e.txt")], at=55, cache=200, creation=7000)
so.result(t[0], "e", at=56)
so.result(p1, "## Q1", at=70)
so.req("a3", text="정리", at=75, cache=300, creation=9000)
for k in (4, 5, 6):
    t = so.req("a%d" % k, [read("/w/f%d.txt" % k)], at=80)
    so.result(t[0], "f", at=81)
run("20991110-aaaa0001", (2099, 11, 10), [("design", "SO", "1", sid(20))], [("SO#1.json", so)],
    plugin="3.50.1", under=arms_root,
    prompts=[("SO#1.md", "/cc-cmds:design-solo-unattended /w/docs/d.md\n")])
di = S(sid(21))
di.user("설계 시작")
for k in (1, 2, 3):
    t = di.req("b%d" % k, [read("/w/g%d.txt" % k)], cache=1000, creation=100)
    di.result(t[0], "g")
run("20991110-aaaa0002", (2099, 11, 10), [("design", "DI", "1", sid(21))], [("DI#1.json", di)],
    plugin="3.50.1", under=arms_root,
    prompts=[("DI#1.md", "/cc-cmds:design-discuss-unattended /w/docs/d.md\n"),
             ("AU#1.md", "/cc-cmds:design-audit-unattended /w/docs/d.md\n")])
for n, (name, prompts) in enumerate([("20991110-aaaa0003", [("X#1.md", "/cc-cmds:implement-unattended x\n")]),
                                     ("20991110-aaaa0004", [("D1#1.md", "/cc-cmds:design-solo-unattended x\n"),
                                                            ("D1#2.md", "/cc-cmds:design-discuss-unattended x\n")])]):
    s = S(sid(30 + n))
    t = s.req("c1", [read("/w/h.txt")])
    s.result(t[0], "h")
    run(name, (2099, 11, 10), [("design", "DU", "1", sid(30 + n))], [("DU#1.json", s)],
        plugin="3.50.1", under=arms_root, prompts=prompts)


def system(s, subtype, at=None, written=None, **more):
    o = {"type": "system", "subtype": subtype, "session_id": s.sid}
    o.update(more)
    if at is not None:
        o["timestamp"] = ts(at)
    if written is not None:
        o["written_at"] = ts(written)
    s.lines.append(o)


def notify(s, tuid, duration_ms, written, tool_uses=1):
    # The real record carries `written_at` and no `timestamp`.
    system(s, "task_notification", written=written, tool_use_id=tuid, status="completed",
           usage={"duration_ms": duration_ms, "tool_uses": tool_uses})


def halt(stage, step, writer="stage"):
    return ("<!-- cc-pipeline-halt v1; writer=%s; reader=router; stage=%s; run=x -->\n\n"
            "**분류**: gate-unanswerable\n**스텝**: %s\n" % (writer, stage, step))


def run2(under, name, rows, logs, prompt=None, ledger_dir=None, doc=None, halts=()):
    """A run like run(), whose ledger rows carry their terminal class — (kind,
    stage, attempt, session, terminal) — with the ledger and the manifest in
    `ledger_dir`, the manifest naming `doc`, and halt files (path under
    `halt/`, text)."""
    d = os.path.join(under, name)
    os.makedirs(os.path.join(d, "log"))
    if prompt is not None:
        os.makedirs(os.path.join(d, "dispatch-prompt"))
        open(os.path.join(d, "dispatch-prompt", "X#1.md"), "w").write(prompt + " /w/d.md\n")
    open(os.path.join(d, "started-at"), "w").write("4099766400\n")
    ld = ledger_dir or os.path.join(base, "ledgers", os.path.basename(under))
    if not os.path.isdir(ld):
        os.makedirs(ld)
    lp = os.path.join(ld, name + ".md")
    with open(lp, "w") as f:
        f.write("# 런\n\n")
        for kind, stage, attempt, session, term in rows:
            f.write("- `stage-result` | 교대=1 | 세그먼트=- | 스테이지=%s | 종류=%s | 종료 코드=0 | "
                    "실행 버전=%s | 세션 id=%s | 종단 부류=%s | prev=x\n" % (stage, kind, attempt, session, term))
    if doc is not None:
        open(os.path.join(ld, name + ".plan.md"), "w").write("# 매니페스트\n\n**설계 문서**: %s\n" % doc)
    open(os.path.join(d, "ledger-path"), "w").write(lp + "\n")
    pd = os.path.join(d, "plugin", "cc-cmds", ".claude-plugin")
    os.makedirs(pd)
    json.dump({"name": "cc-cmds", "version": "3.50.1"}, open(os.path.join(pd, "plugin.json"), "w"))
    for rel, text in halts:
        p = os.path.join(d, "halt", rel)
        if not os.path.isdir(os.path.dirname(p)):
            os.makedirs(os.path.dirname(p))
        open(p, "w").write(text)
    for logname, s in logs:
        s.write(os.path.join(d, "log", logname))


def one_read(n):
    s = S(sid(n))
    t = s.req("o1", [read("/w/o.txt")])
    s.result(t[0], "o")
    return s


def explore(background=None, kind="Explore"):
    inp = {"description": "탐색", "prompt": "질문", "subagent_type": kind}
    if background is not None:
        inp["run_in_background"] = background
    return ("Agent", inp)


SOLO_SKILL = "/cc-cmds:design-solo-unattended"
DISCUSS_SKILL = "/cc-cmds:design-discuss-unattended"

# Fifth runs root `runs-del`: one solo run, two design logs. Counted by hand:
#
# DL#1 — four delegates, eleven lead requests q1..q11 and no chain.
#   B1 (q1, Explore, run_in_background): its notification (written_at 100,
#     duration 90000 ms) is the return → wall 90; the first lead request after
#     it is q3 (creation 80000, cold); the first after its tool_result is q2
#     (creation 100, not cold); idle q3 - q2 = 75 s; one read-only request
#     (q3) before the Edit q4; the user text after the notification holds two
#     lines starting with `미정`. Its request b1m1 calls the gate twice (exec
#     and snapshot) and once behind `bash`, which is not a gate call; the exec
#     result comes 30 s later. 2 requests, 3 tool calls → rho 1.827.
#   B2 (q5, Explore, no flag, async result text): no notification → its last
#     record (150) is the return → wall 30; q6 (creation 90000) follows both
#     the return and the result. 2 requests, 1 tool call → rho 5.482.
#   F1 (q7, Explore, foreground): a notification after its result → source
#     notification, wall 45; q8 (creation 5000) follows. rho 2.741.
#   F2 (q9, general-purpose, foreground): no notification → tool_result,
#     wall 30; q10 (creation 65000). Not an Explore delegate.
#   Decoys: a second notification of B1 (a SendMessage resume) and the
#     notification of a background Bash call (q11) change nothing.
# DL#2 — skill reads and compaction: k1 (SKILL.md, 5 chars) and k2 (x.md, 3)
#   are entry; after a compact_boundary k3 reads SKILL.md again (recovery, 5);
#   after a second one k4 reads SKILL.md and the new y.md (entry, 5 + 2). One
#   chain k1..k4 of four requests and five calls.
# Row design/solo (2 stages): Explore B1, B2, F1 → cold n 3, cold 2 (66.7%),
#   at the result 1 (33.3%), background 100%, foreground 0%; rho median 2.741;
#   walls [30, 45, 90] → p90 90, over 240 0%. Absorbed tool calls 3+1+1 = 5:
#   M1 = (5/2.741) / (4 + 5/2.741) = 0.3132, call share 5/(5+5) = 0.5; M2 =
#   1 of 2 stages without a chain starting by the third request = 50%.
#   Skill per stage: entry 3/2, recovery 1/2, chars 15/2 and 5/2; compactions
#   2/2; recovery per compaction 1/2; skill max 4.
del_root = os.path.join(base, "runs-del")
os.makedirs(del_root)
DR = os.path.join(del_root, "20991112-dddd0001")
dl = S(sid(50))
dl.user("설계 시작", at=0)
b1 = dl.req("q1", [explore(True)], at=10, creation=10)[0]
dl.result(b1, "Async agent launched successfully. agentId: a1", at=11)
t = dl.req("q2", [read("/w/a.txt")], at=30, creation=100)
dl.result(t[0], "a", at=31)
g = dl.req("b1m1", [exec_("git status"), snapshot(),
                    ("Bash", {"command": "bash " + GATE + " exec --surface 읽기 -- ls"})], parent=b1, at=40)
dl.result(g[0], "x", parent=b1, at=70)
dl.req("b1m2", text="보고", parent=b1, at=80)
notify(dl, b1, 90000, written=100, tool_uses=3)
dl.user("미정: 하나\n  미정 둘\n확정 셋", at=101)
t = dl.req("q3", [read("/w/b.txt")], at=105, creation=80000)
dl.result(t[0], "b", at=106)
notify(dl, b1, 1000, written=107)
t = dl.req("q4", [edit()], at=110)
dl.result(t[0], "ok", at=111)
b2 = dl.req("q5", [explore()], at=120)[0]
dl.result(b2, "Async agent launched successfully. agentId: a2", at=121)
dl.req("b2m1", [read("/w/c.txt")], parent=b2, at=130)
dl.req("b2m2", text="보고", parent=b2, at=150)
t = dl.req("q6", [read("/w/d.txt")], at=160, creation=90000)
dl.result(t[0], "d", at=161)
f1 = dl.req("q7", [explore()], at=200)[0]
dl.req("f1m1", [read("/w/e.txt")], parent=f1, at=210)
dl.result(f1, "## 보고", at=240)
notify(dl, f1, 45000, written=241)
t = dl.req("q8", [read("/w/f.txt")], at=250, creation=5000)
dl.result(t[0], "f", at=251)
f2 = dl.req("q9", [explore(kind="general-purpose")], at=300)[0]
dl.req("f2m1", [read("/w/g.txt")], parent=f2, at=310)
dl.result(f2, "## 보고", at=330)
t = dl.req("q10", [read("/w/h.txt")], at=340, creation=65000)
dl.result(t[0], "h", at=341)
t = dl.req("q11", [("Bash", {"command": "sleep 1", "run_in_background": True})], at=400)
dl.result(t[0], "Command running in background with ID: x", at=401)
notify(dl, t[0], 1000, written=410)
sk = S(sid(51))
sk.user("설계 시작")
SKILL = DR + "/plugin/cc-cmds/skills/design-solo-unattended/SKILL.md"
t = sk.req("k1", [read(SKILL)])
sk.result(t[0], "abcde")
t = sk.req("k2", [read(DR + "/plugin/cc-cmds/skills/_common/x.md")])
sk.result(t[0], "xyz")
system(sk, "compact_boundary")
t = sk.req("k3", [read(SKILL)])
sk.result(t[0], "abcde")
system(sk, "compact_boundary")
t = sk.req("k4", [read(SKILL), read(DR + "/plugin/cc-cmds/skills/_common/y.md")])
sk.result(t[0], "abcde")
sk.result(t[1], "12")
t = sk.req("k5", [edit()])
sk.result(t[0], "ok")
run("20991112-dddd0001", (2099, 11, 12), [("design", "DL", "1", sid(50)), ("design", "DL", "2", sid(51))],
    [("DL#1.json", dl), ("DL#2.json", sk)], plugin="3.50.1", under=del_root,
    prompts=[("DL#1.md", SOLO_SKILL + " /w/d.md\n")])

# Sixth runs root `runs-dist`: three solo runs for the terminal classes, the
# halt records and the audit findings. Counted by hand:
# Run DA, design attempts S1#1 (park, re-entered by S1#2 which ends normally:
#   settled), S1#2 (normal), S2#1 (park, never re-entered: abnormal), S3#1
#   (crash: abnormal), and a review attempt. Its halt/ holds ladder records of
#   S1#1, S1#2 and S2#1, a non-ladder record of S3#1, an answer file without
#   the header, a gate record, shift/S9#1 (no ledger row: unpaired) and two
#   renamed malformed records. Read 5, unpaired 1, malformed 2; open ladder
#   stops S1#1 and S2#1 (S1#2 ended normally).
# Runs DB and DC: one normal design attempt each; DC's ledger has no manifest.
# Row design/solo: 6 attempts with a terminal class, abnormal 2, open ladder 2.
# Audit: DA's document maps to the report without a run id (10), not to the
#   one carrying another run id (3); DB's maps to the report carrying its own
#   run id (7), not to one carrying another (4); DC maps to none. Mean of
#   the two runs 8.5 (DA's four attempts count once), max 10.
dist_root = os.path.join(base, "runs-dist")
os.makedirs(dist_root)
run2(dist_root, "20991120-dd000001",
     [("design", "S1", "1", sid(40), "의도된 park"), ("design", "S1", "2", sid(41), "정상 완료"),
      ("design", "S2", "1", sid(42), "의도된 park"), ("design", "S3", "1", sid(43), "크래시"),
      ("review", "RV", "1", sid(44), "정상 완료")],
     [("S1#1.json", one_read(40)), ("S1#2.json", one_read(41)), ("S2#1.json", one_read(42)),
      ("S3#1.json", one_read(43)), ("RV#1.json", one_read(44))],
     prompt=SOLO_SKILL, doc="w/docs/alpha.md",
     halts=[("S1#1.md", halt("S1#1", "Step 7U ladder-unsettled — 잔여")),
            ("S1#2.md", halt("S1#2", "Step 7U ladder-unsettled — 잔여")),
            ("S2#1.md", halt("S2#1", "Step 7U ladder-unsettled — 잔여")),
            ("S3#1.md", halt("S3#1", "Step 3 구현 중 반증")),
            ("S1#1.answer.md", "# 답\n\n잔여로 두고 동결\n"),
            ("gate-1.md", halt("S3#1", "Step 7U ladder-unsettled", writer="gate")),
            ("shift/S9#1.md", halt("S9#1", "Step 7U ladder-unsettled")),
            ("S2#1.md.malformed", "x\n"), ("S2#1.md.malformed-2", "x\n")])
run2(dist_root, "20991120-dd000002", [("design", "S1", "1", sid(45), "정상 완료")],
     [("S1#1.json", one_read(45))], prompt=SOLO_SKILL, doc="`w/docs/beta.md`")
run2(dist_root, "20991120-dd000003", [("design", "S1", "1", sid(46), "정상 완료")],
     [("S1#1.json", one_read(46))], prompt=SOLO_SKILL)
AUDIT_HEAD = "# population: x\n# fenced  n=2\ndoc\tunique_defects\tfrozen_bytes\tdefects_per_kb\n"
open(os.path.join(base, "audit1.tsv"), "w").write(
    AUDIT_HEAD + "w-docs-alpha.md\t10\t-\t-\nw-docs-beta.20991119-ffffffff.md\t4\t-\t-\n"
    "# missing-fence  n=0\n")
open(os.path.join(base, "audit2.tsv"), "w").write(
    AUDIT_HEAD + "w-docs-beta.20991120-dd000002.md\t7\t-\t-\nw-docs-alpha.20991101-eeeeeeee.md\t3\t-\t-\n"
    "# missing-fence  n=1\nw-docs-gamma.md\n")

# Seventh runs root `runs-judge`, for the judgment. Counted by hand:
# JS (solo): 50 design attempts S01..S50, two lead requests each; S01..S10
#   call two foreground Explore delegates and the rest one → 60 returned
#   delegates, each 1 request and 1 tool call (rho 2.741). The request after
#   the returns has creation 70000 (cold) in S01..S06 and 100 elsewhere →
#   cold 12 of 60 = 20%. S50 crashes → abnormal 1/50. Summed weighted units
#   1.25 × (6×70000 + 44×100) / 50 = 10610 per stage. No chain.
# JD (discuss): D1#1..D5#1 with 60 reads each (eligible; one chain of 60
#   each), D5#1 parked and re-entered by D5#2 with 2 reads (not eligible).
#   One compact_boundary in D1#1 → 0.2 per eligible stage. D2#1 has a ladder
#   halt but ended normally.
# JU: a design run naming both arms (`design/미상`), one chain of three.
# JD2 (discuss): D1#1 with 60 reads and D1#2 with 2 → one eligible stage.
# Audit: JS's document 5, JD's 30.
judge_root = os.path.join(base, "runs-judge")
os.makedirs(judge_root)
logs, rows = [], []
for k in range(1, 51):
    s = S(sid(100 + k))
    s.user("설계 시작", at=0)
    ids = s.req("q1", [explore()] * (2 if k <= 10 else 1), at=10)
    for i, p in enumerate(ids):
        s.req("p%d" % i, [read("/w/p.txt")], parent=p, at=20)
        s.result(p, "## 보고", at=30)
    s.req("q2", [read("/w/q.txt")], at=40, creation=70000 if k <= 6 else 100)
    logs.append(("S%02d#1.json" % k, s))
    rows.append(("design", "S%02d" % k, "1", sid(100 + k), "크래시" if k == 50 else "정상 완료"))
run2(judge_root, "20991201-11111111", rows, logs, prompt=SOLO_SKILL, doc="w/docs/solo.md")


def reads(n, count, compact=False):
    s = S(sid(n))
    s.user("설계 시작")
    for k in range(count):
        t = s.req("r%d" % k, [read("/w/r%d.txt" % k)])
        s.result(t[0], "r")
        if compact and k == 0:
            system(s, "compact_boundary")
    return s


run2(judge_root, "20991202-22222222",
     [("design", "D%d" % k, "1", sid(200 + k), "의도된 park" if k == 5 else "정상 완료") for k in range(1, 6)]
     + [("design", "D5", "2", sid(206), "정상 완료")],
     [("D%d#1.json" % k, reads(200 + k, 60, compact=k == 1)) for k in range(1, 6)]
     + [("D5#2.json", reads(206, 2))],
     prompt=DISCUSS_SKILL, doc="w/docs/disc.md",
     halts=[("D2#1.md", halt("D2#1", "Step 7U ladder-unsettled"))])
both = S(sid(210))
for k in range(3):
    t = both.req("u%d" % k, [read("/w/u%d.txt" % k)])
    both.result(t[0], "u")
run2(judge_root, "20991203-33333333", [("design", "U1", "1", sid(210), "정상 완료")],
     [("U1#1.json", both)], prompt=SOLO_SKILL + " " + DISCUSS_SKILL)
run2(judge_root, "20991204-44444444",
     [("design", "D1", "1", sid(220), "정상 완료"), ("design", "D1", "2", sid(221), "정상 완료")],
     [("D1#1.json", reads(220, 60)), ("D1#2.json", reads(221, 2))], prompt=DISCUSS_SKILL)
open(os.path.join(base, "audit-judge.tsv"), "w").write(
    AUDIT_HEAD + "w-docs-solo.md\t5\t-\t-\nw-docs-disc.md\t30\t-\t-\n# missing-fence  n=0\n")
for fname, names in (("solo.txt", ["20991201-11111111", "20991203-33333333"]),
                     ("solo-only.txt", ["20991201-11111111"]),
                     ("disc.txt", ["20991202-22222222"]), ("disc-short.txt", ["20991204-44444444"])):
    open(os.path.join(base, fname), "w").write("\n".join(names) + "\n")

# Eighth runs root `runs-proc`, for the judgment input procedure: the ledgers
# and manifests sit in another repository's `docs/pipeline-run/`, and the audit
# reports under the directory of the design document. Run P1's manifest names
# the document by its key (22 unique defects); run P2's names it by an absolute
# path inside that repository, whose key is `docs/delta.md` (4, in a report
# carrying P2's run id). Mean 13, max 22.
proc_root = os.path.join(base, "runs-proc")
os.makedirs(proc_root)
other = os.path.join(base, "other")
os.makedirs(os.path.join(other, ".git"))
docdir = os.path.join(base, "docbase", "docs")
reports = os.path.join(docdir, "docs", "design-audit")
os.makedirs(reports)
gamma_key = os.path.join(docdir, "gamma.md").lstrip("/")
REPORT = ("<!-- cc-design-audit v1 -->\n# 감사\n\n<!-- cc-design-audit-disclosure v1 begin -->\n"
          "**고유 결함 수**: %d\n<!-- /cc-design-audit-disclosure v1 end -->\n")
open(os.path.join(reports, gamma_key[:-3].replace("/", "-") + ".md"), "w").write(REPORT % 22)
open(os.path.join(reports, "docs-delta.20991125-aaaa0012.md"), "w").write(REPORT % 4)
open(os.path.join(reports, "reader-1.md"), "w").write(REPORT % 99)
pr_dir = os.path.join(other, "docs", "pipeline-run")
run2(proc_root, "20991125-aaaa0011", [("design", "S1", "1", sid(300), "정상 완료")],
     [("S1#1.json", one_read(300))], prompt=SOLO_SKILL, ledger_dir=pr_dir, doc=gamma_key)
run2(proc_root, "20991125-aaaa0012", [("design", "S1", "1", sid(301), "정상 완료")],
     [("S1#1.json", one_read(301))], prompt=SOLO_SKILL, ledger_dir=pr_dir,
     doc=os.path.join(other, "docs", "delta.md"))


# Ninth to eleventh runs roots `runs-v3`, `runs-v3b`, `runs-v3c`, for the
# `solo-read-v3` window list and judgment. Each design attempt is `chain`
# reads, one request each with cache read `cache` and no creation, so one chain
# of `chain` requests and chain share 100%. Counted by hand:
# runs-v3 (version 3.90.0 unless noted; started-at in seconds):
#   V0 discuss, 2 attempts, started 500 — no solo stage.
#   V1 solo 20 × (chain 3, cache 1000), started 1000.
#   V2 solo 30 × (chain 5, cache 2000), started 2000.
#   V3 solo 20 × (chain 4, cache 500), started 2000 — ties V2, after it by name.
#   V5 solo 10, no started-at — left out.
#   V6 solo 30, version 3.40.0, started 100 — below the minimum.
#   List: V0, V1, V2 — 3 runs, 0 + 20 + 30 = exactly 50 solo stages.
#   V1+V2: chain requests 20×3 + 30×5 = 210 → 4.2 per stage; chain cache
#   20×3×1000 + 30×5×2000 = 360000 → 7200 per stage; weighted 0.1 × 7200 = 720.
#   V3 alone: 20 stages, chain requests 4.0 per stage.
# runs-v3b: W1 solo 30 (1000), W4 naming both arms, 1 attempt (1500), W2 solo
#   30 (2000), W3 solo 10 (3000). List: W1, W4, W2 — 3 runs, 60 solo stages.
# runs-v3c: Z1 solo 10 × (chain 3, cache 1000), started 1000 — below 50.
def chained(n, count, cache):
    s = S(sid(n))
    s.user("설계 시작")
    for k in range(count):
        t = s.req("c%d" % k, [read("/w/c%d.txt" % k)], cache=cache)
        s.result(t[0], "c")
    return s


def run3(under, name, started, attempts, chain=3, cache=1000, prompt=SOLO_SKILL, version="3.90.0"):
    rows = [("design", "S%02d" % k, "1", sid(400 + k), "정상 완료") for k in range(1, attempts + 1)]
    logs = [("S%02d#1.json" % k, chained(400 + k, chain, cache)) for k in range(1, attempts + 1)]
    run2(under, name, rows, logs, prompt=prompt)
    d = os.path.join(under, name)
    if started is None:
        os.remove(os.path.join(d, "started-at"))
    else:
        open(os.path.join(d, "started-at"), "w").write("%d\n" % started)
    pj = os.path.join(d, "plugin", "cc-cmds", ".claude-plugin", "plugin.json")
    json.dump({"name": "cc-cmds", "version": version}, open(pj, "w"))


v3 = os.path.join(base, "runs-v3")
run3(v3, "20991301-aaaa0000", 500, 2, chain=2, prompt=DISCUSS_SKILL)
run3(v3, "20991301-aaaa0001", 1000, 20, chain=3, cache=1000)
run3(v3, "20991301-aaaa0002", 2000, 30, chain=5, cache=2000)
run3(v3, "20991301-aaaa0003", 2000, 20, chain=4, cache=500)
run3(v3, "20991301-aaaa0005", None, 10)
run3(v3, "20991301-aaaa0006", 100, 30, version="3.40.0")
v3b = os.path.join(base, "runs-v3b")
run3(v3b, "20991302-bbbb0001", 1000, 30)
run3(v3b, "20991302-bbbb0004", 1500, 1, prompt=SOLO_SKILL + " " + DISCUSS_SKILL)
run3(v3b, "20991302-bbbb0002", 2000, 30)
run3(v3b, "20991302-bbbb0003", 3000, 10)
run3(os.path.join(base, "runs-v3c"), "20991303-cccc0001", 1000, 10, chain=3, cache=1000)
for fname, names in (("v3-solo.txt", ["20991301-aaaa0001", "20991301-aaaa0002"]),
                     ("v3-short.txt", ["20991301-aaaa0003"])):
    open(os.path.join(base, fname), "w").write("\n".join(names) + "\n")

# Twelfth runs root `runs-gate`: one solo run, one design log GW#1 for the gate
# call, gate latency and missed cache rewrite fields. A request's context is
# its cache read + cache creation + input tokens; a request's start is the last
# lead user or notification record at or before its first record. Counted by
# hand (seconds):
#   g1 at 10, three gate calls, results at 40, 100, 400 → latencies 30, 60,
#     300; ctx 1000 + 30000 = 31000; start 0 (the first user text).
#   g2 at 410, one gate call, result at 420 → latency 10; cache 1000 → missed
#     30000; start 400, gap 400, g1 had calls, wait 400 - 10 = 390 → slow_tool.
#     ctx 31000.
#   A member's gate call at 415 is not a lead gate call.
#   g3 at 430, no call; cache 31000 → missed 0; ctx 31000 + 10000 + 5000 input.
#   A notification written at 900.
#   g4 at 905, one Read (result 910); cache 1000 → missed 45000; start 900, gap
#     480, g3 had no call → wait_notification. ctx 21000.
#   g5 records at 920 (Read, result 1260) and 1250; cache 1000 → missed 20000;
#     start 910, gap 10 → within_ttl. ctx 51000.
#   g6 at 1270, one Read (result 1440); cache 1000 → missed 50000; start 1260,
#     gap 350, wait 10, g5 generated 1250 - 910 = 340 → long_generation. ctx
#     21000.
#   g7 records at 1450 (Read, result 1780) and 1650; cache 17000 → missed 4000,
#     below 5000, not counted. ctx 37000.
#   g8 at 1790, one gate call whose result has no time (no latency); cache
#     12000 → missed 25000; start 1780, gap 340, wait 130, generation 210 →
#     gen_plus_tool. ctx 32000.
#   g9 without a time: one gate call and one `bash <gate>` call (not a gate
#     call); its missed 31000 is not counted.
# Gate calls 3 + 1 + 1 + 1 = 6, one response with three or more; latencies
# [10, 30, 60, 300] → p50 60, p90 300, p99 300.
gate_root = os.path.join(base, "runs-gate")
os.makedirs(gate_root)
gw = S(sid(500))
gw.user("설계 시작", at=0)
t = gw.req("g1", [exec_("git grep -n a"), exec_("git grep -n b"), exec_("git grep -n c")],
           at=10, cache=1000, creation=30000)
gw.result(t[0], "a", at=40)
gw.result(t[1], "b", at=100)
gw.result(t[2], "c", at=400)
t = gw.req("g2", [exec_("git status")], at=410, cache=1000, creation=30000)
mt = gw.req("gm1", [exec_("git log")], parent="toolu_member", at=415)
gw.result(mt[0], "m", parent="toolu_member", at=416)
gw.result(t[0], "s", at=420)
gw.req("g3", text="생각", at=430, cache=31000, creation=10000, input_tokens=5000)
notify(gw, "toolu_none", 1000, written=900)
t = gw.req("g4", [read("/w/g4.txt")], at=905, cache=1000, creation=20000)
gw.result(t[0], "x", at=910)
t = gw.req("g5", [read("/w/g5.txt")], at=920)
gw.req("g5", text="정리", at=1250, cache=1000, creation=50000)
gw.result(t[0], "x", at=1260)
t = gw.req("g6", [read("/w/g6.txt")], at=1270, cache=1000, creation=20000)
gw.result(t[0], "x", at=1440)
t = gw.req("g7", [read("/w/g7.txt")], at=1450)
gw.req("g7", text="정리", at=1650, cache=17000, creation=20000)
gw.result(t[0], "x", at=1780)
t = gw.req("g8", [exec_("git status")], at=1790, cache=12000, creation=20000)
gw.result(t[0], "x")
gw.req("g9", [exec_("git log"), ("Bash", {"command": "bash " + GATE + " exec --surface 읽기 -- ls"})],
       cache=1000)
run("20991401-aaaa0001", (2099, 11, 20), [("design", "GW", "1", sid(500))], [("GW#1.json", gw)],
    plugin="3.50.1", under=gate_root, prompts=[("GW#1.md", SOLO_SKILL + " /w/d.md\n")])
PY
python3 -B "$tmp/gen.py" "$tmp"
R="$tmp/runs"
IM="20991102-aaaaaaaa/IM#1"

j() { jq -r "$1" <<< "$out"; }
v() { jq -r --arg id "$1" '.samples[] | select(.id == $id) | .verdict' <<< "$out"; }

# ---- the window holding R1 only ----------------------------------------------
out=$(python3 -B "$measure" --runs-root "$R" --since 2099-11-01 --until 2099-11-30 --json --sample 50 --seed 1); rc=$?
check "창: rc 0" "$rc" "0"
check "창: 읽은 런 하나" "$(j .scope.runs)" "1"
check "창: --since 와 --until 이 둘 다 시작일로 건너뛴다" "$(j .scope.skipped_since)" "2"
check "창: ledger-path 없는 런은 건너뛴 수에 든다" "$(j .scope.skipped_incomplete)" "1"
check "창: 시도 로그 셋 (시프트 로그는 세지 않는다)" "$(j .scope.attempt_logs)" "3"
check "창: 짝 없는 로그 하나가 미분류" "$(j .scope.unclassified_logs)" "1"
check "구현 리드 요청 (같은 메시지 id 는 한 요청, 구성원 제외)" "$(j .kinds.implement.lead_requests)" "13"
check "구현 호출 하나인 요청 비율" "$(j '.kinds.implement.single_tool_pct * 100 | round')" "8462"
check "구현 읽기 전용 요청 비율" "$(j '.kinds.implement.read_only_pct * 100 | round')" "7692"
check "연쇄 둘 (길이 2 구간과 홀로 선 읽기는 세지 않는다)" "$(j .kinds.implement.chains)" "2"
check "연쇄 안 요청 일곱" "$(j .kinds.implement.chain_requests)" "7"
check "판정한 호출 여섯" "$(j .kinds.implement.judged_calls)" "6"
check "묶을 수 있었던 호출 둘" "$(j .kinds.implement.batchable_calls)" "2"
check "줄일 수 있었던 요청 둘 (C1 1, C2 1)" "$(j .kinds.implement.reducible_requests)" "2"
check "게이트 exec 읽기 셋 (워크트리쓰기 exec 는 아님)" "$(j .kinds.implement.exec_reads)" "3"
check "전용 읽기 일곱" "$(j .kinds.implement.dedicated_reads)" "7"
check "snapshot 하나" "$(j .kinds.implement.snapshot_calls)" "1"
check "exec 읽기 대기 합 1.9h" "$(j '.kinds.implement.exec_read_wait_h * 10 | round')" "19"
check "연쇄 요청 벽시계 합 2.3h" "$(j '.kinds.implement.chain_wall_h * 10 | round')" "23"
check "시각 없는 호출 하나" "$(j .kinds.implement.untimed_calls)" "1"
check "연쇄 캐시 읽기 (id 마다 마지막 기록 값 한 번)" "$(j .kinds.implement.chain_cache_read_tokens)" "7000"
check "줄일 수 있었던 캐시 읽기 추정" "$(j '.kinds.implement.reducible_cache_read_est == 2000')" "true"
check "리뷰 연쇄 하나에 묶을 수 있었던 호출 둘" "$(j '[.kinds.review.chains, .kinds.review.batchable_calls] | join(",")')" "1,2"
check "리뷰 줄일 수 있었던 요청 둘 (깊이 1)" "$(j .kinds.review.reducible_requests)" "2"
check "리뷰 시각 없는 호출 셋, 벽시계 0" "$(j '[.kinds.review.untimed_calls, .kinds.review.chain_wall_h == 0] | join(",")')" "3,true"
check "리뷰 캐시 없음 → 추정 0" "$(j '.kinds.review.reducible_cache_read_est == 0')" "true"
check "요청 없는 종류의 비율은 null" "$(j .kinds.design.batchable_call_pct)" "null"
check "미분류 행이 그 로그의 요청을 싣는다" "$(j .unclassified.lead_requests)" "1"
check "합계는 분류된 종류만 더한다" "$(j .total.lead_requests)" "16"
check "합계 연쇄 셋" "$(j .total.chains)" "3"
check "구성원 레코드는 위임 요청 하나로 센다" \
  "$(j '[.kinds.implement.delegate_requests, .kinds.implement.delegate_cache_read_tokens] | join(",")')" "1,5"
check "리드 요청 전체 캐시 읽기 (연쇄 밖 포함)" "$(j .kinds.implement.lead_all_cache_read_tokens)" "7000"
check "합산 캐시 읽기 = 리드 + 위임" "$(j .kinds.implement.summed_cache_read_tokens)" "7005"
check "리드 Agent 호출이 없는 위임 항목: 종류·벽시계·반환 직후 값은 null" \
  "$(j '.kinds.implement.delegate_calls | map("\(.id) \(.subagent_type) \(.wall_seconds) \(.next_lead_cache_creation) \(.rho_est * 1000 | round)") | join(";")')" \
  "20991102-aaaaaaaa/IM#1/toolu_member null null null 2741"
check "위임 없는 리뷰 행의 새 필드는 0" \
  "$(j '[.kinds.review.delegate_requests, .kinds.review.agent_calls, .kinds.review.summed_cache_read_tokens, .kinds.review.lead_cache_creation_tokens, (.kinds.review.delegate_calls | length)] | join(",")')" "0,0,0,0,0"
check "설계 스테이지가 없으면 갈래 행은 비고 구성 고정 값은 null" \
  "$(j '[.arms["design/solo"].stages, .arms["design/미상"].stages, .design_fixed_mix.chain_requests_pct, .design_fixed_mix.unknown_stages] | join(",")')" "0,0,,0"

# ---- mechanical verdicts -----------------------------------------------------
check "표본 N 초과 → 판정 대상 전부 (여덟)" "$(j '.samples | length')" "8"
check "둘째 요청의 경로가 첫 요청 결과에 처음 나옴 → 의존" "$(v "$IM/tu_m2_1")" "의존"
check "경로가 연쇄 앞 user 글에 있음 → 독립" "$(v "$IM/tu_m3_1")" "독립"
check "exec 읽기의 경로 인자 → 의존" "$(v "$IM/tu_m3_2")" "의존"
check "경로 끝 두 요소 맞춤 → 의존 (구성원 글은 원천이 아니다)" "$(v "$IM/tu_m6_1")" "의존"
check "snapshot 은 토큰이 없어 독립" "$(v "$IM/tu_m7_1")" "독립"
check "한 줄 범위 토큰 → 의존" "$(v "$IM/tu_m8_1")" "의존"
check "한 줄 범위 의존의 근거는 연쇄 둘째 요청 (경로는 연쇄 앞에 있어 근거가 아니다)" \
  "$(jq -r --arg id "$IM/tu_m8_1" '.samples[] | select(.id == $id) | .evidence | map("\(.token)@\(.request)") | join(",")' <<< "$out")" "286-286@2"
check "표본의 위치" \
  "$(jq -r --arg id "$IM/tu_m8_1" '.samples[] | select(.id == $id) | .position | "\(.chain_first_request),\(.chain_length),\(.request_in_chain),\(.call_in_request)"' <<< "$out")" "5,4,4,1"
check "앞 요청은 가까운 넷까지 (넷째 요청은 앞 셋)" \
  "$(jq -r --arg id "$IM/tu_m8_1" '.samples[] | select(.id == $id) | .previous | map(.request_in_chain) | join(",")' <<< "$out")" "1,2,3"
check "연쇄 앞 원천 글에 없는 토큰은 없음" \
  "$(jq -r --arg id "$IM/tu_m8_1" '.samples[] | select(.id == $id) | .tokens[] | select(.type == "range") | .before_chain' <<< "$out")" "없음"
check "줄 범위 토큰은 그 Read 의 파일을 든다" \
  "$(jq -r --arg id "$IM/tu_m8_1" '.samples[] | select(.id == $id) | .tokens[] | select(.type == "range") | "\(.token) \(.file)"' <<< "$out")" "286-286 /w/zz/q.txt"
check "연쇄 앞 원천 글에 있던 토큰은 그 자리를 싣는다" \
  "$(jq -r --arg id "$IM/tu_m3_1" '.samples[] | select(.id == $id) | .tokens[0].before_chain | test("작업: /w/docs/design.md")' <<< "$out")" "true"
all="$out"

# ---- line ranges, sub-tokens, subcommands (runs-tok) --------------------------
TK="20991105-eeeeeeee/TK#1"
out=$(python3 -B "$measure" --runs-root "$tmp/runs-tok" --json --sample 50 --seed 1); rc=$?
check "토큰 규칙 픽스처: rc 0" "$rc" "0"
check "토큰 규칙 픽스처: 판정한 호출 열셋" "$(j .kinds.implement.judged_calls)" "13"
check "토큰 규칙 픽스처: 묶을 수 있었던 호출 여덟" "$(j .kinds.implement.batchable_calls)" "8"
check "같은 줄에 그 파일이 붙은 표지가 줄 범위 안 → 의존" "$(v "$TK/tu_t2_1")" "의존"
check "줄 범위 의존의 근거" \
  "$(jq -r --arg id "$TK/tu_t2_1" '.samples[] | select(.id == $id) | .evidence | map("\(.token)@\(.request) \(.file)") | join(",")' <<< "$out")" "280-299@1 /w/r/one.py"
check "다른 파일에 붙은 표지 → 독립" "$(v "$TK/tu_t2_2")" "독립"
check "같은 파일 Read 결과의 줄 머리 → 의존" "$(v "$TK/tu_t3_1")" "의존"
check "범위 안 표지가 연쇄 앞의 같은 파일 결과에도 있음 → 독립" "$(v "$TK/tu_u2_1")" "독립"
check "하위 토큰 Bar9 → 의존" "$(v "$TK/tu_v2_1")" "의존"
check "소문자 조각만 앞 결과에 나옴 → 독립" "$(v "$TK/tu_v2_2")" "독립"
check "awk 조건의 하위 토큰 15728 → 의존" "$(v "$TK/tu_v2_3")" "의존"
check "git worktree list 는 앞 결과에 list 가 있어도 독립" "$(v "$TK/tu_w2_1")" "독립"
check "git status --short 는 앞 결과에 status 가 있어도 독립" "$(v "$TK/tu_w2_2")" "독립"
check "gh pr view 1829 의 1829 → 의존" "$(v "$TK/tu_w3_1")" "의존"
check "하위 명령 낱말은 토큰이 아니다" \
  "$(jq -r --arg id "$TK/tu_w3_1" '.samples[] | select(.id == $id) | [.tokens[].token] | join(",")' <<< "$out")" "1829"
printf '%s\n' "$out" > "$tmp/tok.json"
tlist=$(python3 -B "$measure" --render "$tmp/tok.json" --samples)
case "$tlist" in
  *'- 토큰 range "280-299" 파일 "/w/r/one.py":'*) pass "표본 목록이 줄 범위와 그 파일을 싣는다" ;;
  *) fail "표본 목록이 줄 범위와 그 파일을 싣는다 — $tlist" ;;
esac
case "$tlist" in
  *독립*|*의존*) fail "토큰 규칙 표본 목록에 기계 판정 문자열이 없다 — $tlist" ;;
  *) pass "토큰 규칙 표본 목록에 기계 판정 문자열이 없다" ;;
esac

# ---- bundle helper and skill reads (runs-skill) -------------------------------
out=$(python3 -B "$measure" --runs-root "$tmp/runs-skill" --json); rc=$?
check "스킬 읽기 픽스처: rc 0" "$rc" "0"
check "설계 스테이지 셋" "$(j .kinds.design.stages)" "3"
check "도우미 bundle exec 는 읽기로 세어 연쇄가 이어진다 (DS#1 넷, DS#3 셋)" \
  "$(j '[.kinds.design.chains, .kinds.design.chain_requests] | join(",")')" "2,7"
check "bundle exec 는 exec 읽기 하나로 센다 (bundle 이 아닌 하위 명령은 아님)" "$(j .kinds.design.exec_reads)" "1"
check "연쇄 요청 중앙값은 0 인 시도를 넣는다" "$(j .kinds.design.chain_requests_median)" "3"
check "스킬 읽기 요청: 런 사본 아래 skills/*.md 와 lead-read/ 만 센다" "$(j .kinds.design.skill_read_requests)" "3"
check "스킬 읽기 요청 스테이지당 평균" "$(j '.kinds.design.skill_read_requests_per_stage == 1')" "true"
check "스킬 읽기 요청 중앙값은 0 인 시도를 넣는다" "$(j .kinds.design.skill_read_requests_median)" "1"
check "요청 없는 종류의 중앙값은 null" "$(j .kinds.review.chain_requests_median)" "null"
check "합계도 시도별 값으로 중앙값을 낸다" "$(j .total.skill_read_requests_median)" "1"

# ---- delegates, arms and the fixed mix (runs-arms) ----------------------------
out=$(python3 -B "$measure" --runs-root "$tmp/runs-arms" --json); rc=$?
check "갈래 픽스처: rc 0" "$rc" "0"
sol() { jq -r ".arms[\"design/solo\"]$1" <<< "$out"; }
check "설계 행은 네 스테이지 모두" "$(j .kinds.design.stages)" "4"
check "합계는 갈래 행을 더하지 않는다" "$(j .total.stages)" "4"
check "디스패치 명령으로 가른 갈래: 단독 1, 토론 1, 미상 2 (Agent 호출이 있어도 단독)" \
  "$(j '[.arms["design/solo"].stages, .arms["design/discuss"].stages, .arms["design/미상"].stages] | join(",")')" "1,1,2"
check "같은 message.id 의 위임 레코드는 마지막 usage 만 더한다" \
  "$(sol '| [.delegate_requests, .delegate_cache_read_tokens, .delegate_cache_creation_tokens] | join(",")')" "5,15000,1150"
check "리드 캐시 읽기·생성" "$(sol '| [.lead_all_cache_read_tokens, .lead_cache_creation_tokens] | join(",")')" "600,16010"
check "합산 캐시 읽기·생성" "$(sol '| [.summed_cache_read_tokens, .summed_cache_creation_tokens] | join(",")')" "15600,17160"
check "가격 가중 합 = 0.1 × 읽기 + 1.25 × 생성" "$(sol '| .summed_weighted_cache_units * 1000 | round')" "23010000"
check "스테이지당 합산 평균 (한 스테이지)" \
  "$(sol '| [.summed_cache_read_tokens_per_stage, .summed_cache_creation_tokens_per_stage, .summed_weighted_cache_units_per_stage] | map(round) | join(",")')" "15600,17160,23010"
check "리드 Agent 호출 둘" "$(sol .agent_calls)" "2"
check "위임 모델 목록" "$(sol '.delegate_models | join(",")')" "claude-haiku-x,claude-sonnet-x"
check "섞여 온 두 호출의 레코드를 부모별로 모은다" \
  "$(sol '.delegate_calls | map("\(.subagent_type):\(.requests)/\(.tool_calls)/\(.cache_read)/\(.cache_creation)") | join(";")')" \
  "Explore:3/3/8000/800;general-purpose:2/1/7000/350"
check "위임 항목 id" "$(sol '.delegate_calls[0].id')" "20991110-aaaa0001/SO#1/tu_a1_1"
check "벽시계는 호출 기록에서 그 결과까지" "$(sol '.delegate_calls | map(.wall_seconds | round) | join(",")')" "60,40"
check "반환 직후 리드 요청의 캐시 생성" "$(sol '.delegate_calls | map(.next_lead_cache_creation) | join(",")')" "9000,7000"
check "rho_est = 요청 ÷ (호출 ÷ 2.741)" "$(sol '.delegate_calls | map(.rho_est * 1000 | round) | join(",")')" "2741,5482"
check "토론 행의 합산과 가격 가중 합" \
  "$(j '.arms["design/discuss"] | [.summed_cache_read_tokens, .summed_cache_creation_tokens, (.summed_weighted_cache_units | round), .chain_requests] | join(",")')" "3000,300,675,3"
check "구성 고정 값의 연쇄 비율 (52/55·3/55 가중)" "$(j '.design_fixed_mix.chain_requests_pct * 10000 | round')" "514019"
check "구성 고정 값의 합산 캐시 읽기·가격 가중 합" \
  "$(j '.design_fixed_mix | [(.summed_cache_read_tokens_per_stage * 1000 | round), (.summed_weighted_cache_units_per_stage * 1000 | round), (.skill_read_requests_per_stage | round)] | join(",")')" \
  "14912727,21791727,0"
check "미상 스테이지는 구성 고정 값에 들지 않고 수만 센다" "$(j .design_fixed_mix.unknown_stages)" "2"
check "구성 고정 값의 가중치" \
  "$(j '.design_fixed_mix.weights | [(.["design/solo"] * 55 | round), (.["design/discuss"] * 55 | round)] | join(",")')" "52,3"
table=$(python3 -B "$measure" --runs-root "$tmp/runs-arms"); rc=$?
check "갈래 표: rc 0" "$rc" "0"
check "표의 갈래 행은 종류 행 뒤, 미분류 앞" \
  "$(awk -F' [|] ' 'NR > 4 { print $1 }' <<< "$table" | tr '\n' ',')" \
  "design,audit,reconverge,implement,review,lead-fix,design/solo,design/discuss,design/미상,미분류,합계,"

# ---- gate calls, gate latency and missed cache rewrites (runs-gate) -----------
out=$(python3 -B "$measure" --runs-root "$tmp/runs-gate" --json); rc=$?
check "게이트 대기 픽스처: rc 0" "$rc" "0"
check "리드 게이트 호출 여섯 (구성원 호출과 bash 로 감싼 호출은 아님), 셋 이상 실은 응답 하나" \
  "$(sol '| [.lead_gate_calls, .lead_gate3plus_responses] | join(",")')" "6,1"
check "게이트 지연 분위: 앞 게이트 결과(첫 호출은 응답 마지막 레코드)부터, 시각 없는 결과는 뺀다" \
  "$(sol '| [.lead_gate_latency_p50_s, .lead_gate_latency_p90_s, .lead_gate_latency_p99_s] | map(round) | join(",")')" "60,300,300"
check "놓침 재기록 원인별: within_ttl·wait_notification·slow_tool·long_generation·gen_plus_tool" \
  "$(sol '| [.lead_miss_rewrite_within_ttl, .lead_miss_rewrite_wait_notification, .lead_miss_rewrite_slow_tool, .lead_miss_rewrite_long_generation, .lead_miss_rewrite_gen_plus_tool] | join(",")')" \
  "20000,45000,30000,50000,25000"
check "스테이지당 값 (한 스테이지)" \
  "$(sol '| [.lead_gate_calls_per_stage, .lead_gate3plus_responses_per_stage, .lead_miss_rewrite_wait_notification_per_stage] | map(round) | join(",")')" "6,1,45000"
check "게이트 호출 없는 행의 지연 분위는 null" "$(j '.kinds.review.lead_gate_latency_p50_s')" "null"
table=$(python3 -B "$measure" --runs-root "$tmp/runs-gate"); rc=$?
check "게이트 대기 표: rc 0" "$rc" "0"
case "$(head -n 3 <<< "$table" | tail -n 1)" in
  *"lead_gate_latency_p50_s"*"lead_miss_rewrite_gen_plus_tool_per_stage"*) pass "표 머리가 게이트 대기 필드를 싣는다" ;;
  *) fail "표 머리가 게이트 대기 필드를 싣는다 — $table" ;;
esac

# ---- --out --------------------------------------------------------------------
want=$(python3 -B "$measure" --runs-root "$tmp/runs-arms" --json)
got=$(python3 -B "$measure" --runs-root "$tmp/runs-arms" --json --out "$tmp/out.json"); rc=$?
check "--out: rc 0" "$rc" "0"
check "--out: 표준 출력은 비어 있다" "$got" ""
check "--out: 파일에 같은 JSON" "$(cat "$tmp/out.json")" "$want"
python3 -B "$measure" --runs-root "$tmp/runs-arms" --out "$tmp/out2.json" >/dev/null 2>&1; rc=$?
check "--json 없는 --out 은 rc 2" "$rc" "2"
check "--json 없는 --out 은 파일을 만들지 않는다" "$([ -e "$tmp/out2.json" ] && echo 있음 || echo 없음)" "없음"
python3 -B "$measure" --render "$tmp/out.json" --out "$tmp/out3.json" >/dev/null 2>&1; rc=$?
check "--render 와 --out 은 함께 쓸 수 없다" "$rc" "2"

# ---- samples -----------------------------------------------------------------
s1=$(python3 -B "$measure" --runs-root "$R" --since 2099-11-01 --until 2099-11-30 --json --sample 3 --seed 7 | jq -c '[.samples[].id]')
s2=$(python3 -B "$measure" --runs-root "$R" --since 2099-11-01 --until 2099-11-30 --json --sample 3 --seed 7 | jq -c '[.samples[].id]')
check "같은 시드는 같은 표본" "$s1" "$s2"
check "표본 셋" "$(jq length <<< "$s1")" "3"
printf '%s\n' "$all" > "$tmp/all.json"
list=$(python3 -B "$measure" --render "$tmp/all.json" --samples); rc=$?
check "표본 목록: rc 0" "$rc" "0"
case "$list" in
  *독립*|*의존*) fail "표본 목록에 기계 판정 문자열이 없다 — $list" ;;
  *) pass "표본 목록에 기계 판정 문자열이 없다" ;;
esac
check "표본 목록에 표본 여덟" "$(grep -c '^## ' <<< "$list")" "8"
case "$list" in
  *"$IM/tu_m8_1"*"결과 앞 800자"*) pass "표본 목록에 id 와 앞 요청 발췌가 있다" ;;
  *) fail "표본 목록에 id 와 앞 요청 발췌가 있다 — $list" ;;
esac

# ---- agreement ---------------------------------------------------------------
TAB=$(printf '\t')
jq -r '.samples[] | "\(.id)\t\(.verdict)"' "$tmp/all.json" > "$tmp/same.tsv"
{ echo "# 리드 판정"; echo; sed "s|^\($IM/tu_m7_1\)${TAB}독립\$|\1${TAB}의존|" "$tmp/same.tsv"; } > "$tmp/one-off.tsv"
out=$(python3 -B "$measure" --agreement "$tmp/one-off.tsv" "$tmp/all.json"); rc=$?
check "일치율: rc 0" "$rc" "0"
case "$out" in
  *"합계 | 8 | 7 | 87.5% | 1 | 0"*) pass "어긋남 하나 → 일치 일곱, 기계 독립·리드 의존 하나" ;;
  *) fail "어긋남 하나 → 일치 일곱, 기계 독립·리드 의존 하나 — $out" ;;
esac
head -n 7 "$tmp/same.tsv" > "$tmp/missing.tsv"
python3 -B "$measure" --agreement "$tmp/missing.tsv" "$tmp/all.json" >/dev/null 2>&1; rc=$?
check "빠진 id → rc 2" "$rc" "2"
sed "s|${TAB}독립\$|${TAB}모름|" "$tmp/same.tsv" > "$tmp/unknown.tsv"
python3 -B "$measure" --agreement "$tmp/unknown.tsv" "$tmp/all.json" >/dev/null 2>&1; rc=$?
check "모르는 값 → rc 2" "$rc" "2"
{ cat "$tmp/same.tsv"; head -n 1 "$tmp/same.tsv"; } > "$tmp/dup.tsv"
python3 -B "$measure" --agreement "$tmp/dup.tsv" "$tmp/all.json" >/dev/null 2>&1; rc=$?
check "겹친 id → rc 2" "$rc" "2"
{ cat "$tmp/same.tsv"; printf 'no/such/id\t독립\n'; } > "$tmp/extra.tsv"
python3 -B "$measure" --agreement "$tmp/extra.tsv" "$tmp/all.json" >/dev/null 2>&1; rc=$?
check "없는 id → rc 2" "$rc" "2"

# ---- filters -----------------------------------------------------------------
out=$(python3 -B "$measure" --runs-root "$R" --json); rc=$?
check "필터 없음: 읽은 런 셋" "$(j .scope.runs)" "3"
check "필터 없음: 구현 스테이지 둘" "$(j .kinds.implement.stages)" "2"
out=$(python3 -B "$measure" --runs-root "$R" --until 2099-11-30 --json); rc=$?
check "--until 은 뒤의 런을 건너뛴다" "$(j '[.scope.runs, .scope.skipped_since] | join(",")')" "2,1"
out=$(python3 -B "$measure" --runs-root "$R" --min-plugin-version 3.50.0 --json); rc=$?
check "--min-plugin-version: 낮은 판과 사본 없는 런을 건너뛴다" "$(j '[.scope.runs, .scope.skipped_version] | join(",")')" "1,2"
out=$(python3 -B "$measure" --runs-root "$R" --min-plugin-version 9.0.0 --json); rc=$?
check "읽은 런이 없으면 rc 1" "$rc" "1"
check "읽은 런이 없어도 객체를 낸다" "$(j .scope.skipped_version)" "3"
printf '  20991102-aaaaaaaa  \n\n' > "$tmp/names.txt"
out=$(python3 -B "$measure" --runs-root "$R" --min-plugin-version 3.49.0 --names-file "$tmp/names.txt" --json); rc=$?
check "--names-file: rc 0" "$rc" "0"
check "--names-file: 파일의 런만 읽고 나머지는 건너뛴 수에 든다 (판 조건을 만족해도)" \
  "$(j '[.scope.runs, .scope.skipped_names, .scope.skipped_version] | join(",")')" "1,3,0"
check "--names-file: 범위에 파일 경로를 적는다" "$(j .scope.names_file)" "$tmp/names.txt"
check "--names-file: 다른 거르기와 교집합" \
  "$(python3 -B "$measure" --runs-root "$R" --min-plugin-version 3.51.0 --names-file "$tmp/names.txt" --json | jq -r '[.scope.runs, .scope.skipped_version] | join(",")')" "0,1"
printf '20991102-aaaaaaaa\n20991231-nothere\n' > "$tmp/missing-names.txt"
err=$(python3 -B "$measure" --runs-root "$R" --names-file "$tmp/missing-names.txt" --json 2>&1 >/dev/null); rc=$?
check "런 루트에 없는 이름은 rc 2" "$rc" "2"
case "$err" in
  *20991231-nothere*) pass "없는 이름을 표준 오류에 적는다" ;;
  *) fail "없는 이름을 표준 오류에 적는다 — $err" ;;
esac
python3 -B "$measure" --runs-root "$R" --names-file "$tmp/없는파일.txt" --json >/dev/null 2>&1; rc=$?
check "읽을 수 없는 이름 파일은 rc 2" "$rc" "2"

# ---- table -------------------------------------------------------------------
direct=$(python3 -B "$measure" --runs-root "$R" --since 2099-11-01 --until 2099-11-30); rc=$?
check "표: rc 0" "$rc" "0"
check "표: 구분줄" "$(sed -n 4p <<< "$direct" | cut -c1-9)" "--- | ---"
case "$direct" in
  *"implement | 1 | 13 | 84.6% | 76.9% | 2 | 7 | 53.8% | 6 | 2 | 33.3% | 2 | 28.6% | 3 | 7 | 1 | 1.90 | 2.30 | 1 | 7,000 | 2,000"*)
    pass "표에 구현 행이 있다" ;;
  *) fail "표에 구현 행이 있다 — $direct" ;;
esac
python3 -B "$measure" --runs-root "$R" --since 2099-11-01 --until 2099-11-30 --json > "$tmp/w.json"
rendered=$(python3 -B "$measure" --render "$tmp/w.json"); rc=$?
check "--render: rc 0" "$rc" "0"
check "--render 표가 직접 낸 표와 같다" "$rendered" "$direct"

# ---- usage -------------------------------------------------------------------
python3 -B "$measure" --json >/dev/null 2>&1; rc=$?
check "--runs-root 없으면 rc 2" "$rc" "2"
python3 -B "$measure" --runs-root "$R" --since 2099/11/01 >/dev/null 2>&1; rc=$?
check "잘못된 날짜는 rc 2" "$rc" "2"
python3 -B "$measure" --runs-root "$tmp/없음" >/dev/null 2>&1; rc=$?
check "없는 런 루트는 rc 2" "$rc" "2"
python3 -B "$measure" --runs-root "$R" --sample 3 --seed 1 >/dev/null 2>&1; rc=$?
check "--json 없는 --sample 은 rc 2" "$rc" "2"

# ---- --max-plugin-version ------------------------------------------------------
out=$(python3 -B "$measure" --runs-root "$R" --max-plugin-version 3.50.1 --json); rc=$?
check "--max-plugin-version: 상한과 같은 버전과 사본 없는 런을 건너뛴다" \
  "$(j '[.scope.runs, .scope.skipped_version, .scope.max_plugin_version] | join(",")')" "1,2,3.50.1"
out=$(python3 -B "$measure" --runs-root "$R" --min-plugin-version 3.49.0 --max-plugin-version 3.50.2 --json); rc=$?
check "--min 과 --max 는 [하한, 상한) 창" "$(j '[.scope.runs, .scope.skipped_version] | join(",")')" "2,1"

# ---- delegate returns, compaction, M1 and M2 (runs-del) ------------------------
out=$(python3 -B "$measure" --runs-root "$tmp/runs-del" --json); rc=$?
check "위임 반환 픽스처: rc 0" "$rc" "0"
check "위임 항목 넷 (Bash 백그라운드 알림은 위임이 아니다)" "$(sol '.delegate_calls | length')" "4"
check "백그라운드·반환 원천·벽시계·두 정의의 다음 리드 생성" \
  "$(sol '.delegate_calls | map("\(.subagent_type) \(.background) \(.return_source) \(.wall_seconds) \(.next_lead_cache_creation) \(.next_lead_cache_creation_at_result)") | join(";")')" \
  "Explore true notification 90.0 80000 100;Explore true delegate-end 30.0 90000 90000;Explore false notification 45.0 5000 5000;general-purpose false tool_result 30.0 65000 65000"
check "게이트 호출은 argv[0] 이 게이트인 것만 (bash 뒤는 아님)과 그 대기 초" \
  "$(sol '.delegate_calls | map("\(.gate_calls)/\(.gate_seconds)") | join(",")')" "2/30.0,0/0,0/0,0/0"
check "알림 뒤 첫 user 글의 미정 줄 수 (알림이 없는 백그라운드와 글이 없으면 null)" \
  "$(sol '.delegate_calls | map(.undecided_count) | map(tostring) | join(",")')" "2,null,null,null"
check "반환 직후 유휴 초와 읽기 요청 수 (첫 위임)" \
  "$(sol '.delegate_calls[0] | [.idle_seconds, .post_return_lead_read_requests] | join(",")')" "75.0,1"
check "위임별 rho_est" "$(sol '.delegate_calls | map(.rho_est * 1000 | round) | join(",")')" "1827,5482,2741,2741"
check "차가운 반환: Explore 셋 중 새 정의 둘, 옛 정의 하나" \
  "$(sol '| [.cold_return_n, .cold_returns, (.cold_return_pct * 100 | round), .cold_returns_at_result, (.cold_return_pct_at_result * 100 | round)] | join(",")')" \
  "3,2,6667,1,3333"
check "차가운 반환의 백그라운드·포그라운드 나눔" \
  "$(sol '| [.cold_return_pct_background, .cold_return_pct_foreground] | join(",")')" "100.0,0.0"
check "rho 중앙값과 벽시계 p90·240초 넘는 비율" \
  "$(sol '| [(.rho_est_median * 1000 | round), .delegate_wall_seconds_p90, .delegate_wall_over_240_pct] | join(",")')" "2741,90.0,0.0"
check "M1: 흡수 몫 (연쇄 요청 기준·호출 기준)" \
  "$(sol '| [(.absorbed_chain_share * 10000 | round), .absorbed_call_share] | join(",")')" "3132,0.5"
check "M2: 셋째 요청까지 연쇄가 시작하지 않은 스테이지 비율" "$(sol .no_start_chain_stage_pct)" "50.0"
check "압축 수와 entry·recovery 가름 (처음과 다시 읽기를 함께 실은 요청은 entry)" \
  "$(sol '| [.compactions_per_stage, .skill_read_requests_entry, .skill_read_requests_recovery, .skill_read_chars_entry, .skill_read_chars_recovery, .recovery_requests_per_compaction, .skill_read_requests_max] | join(",")')" \
  "1.0,1.5,0.5,7.5,2.5,0.5,4"
check "분모 0 인 행의 새 필드는 null" \
  "$(j '.kinds.review | [.absorbed_chain_share, .absorbed_call_share, .no_start_chain_stage_pct, .cold_return_pct, .rho_est_median, .recovery_requests_per_compaction, .abnormal_terminal_share] | map(tostring) | join(",")')" \
  "null,null,null,null,null,null,null"

# ---- terminal classes, halt records, audit findings (runs-dist) ----------------
out=$(python3 -B "$measure" --runs-root "$tmp/runs-dist" --audit-findings "$tmp/audit1.tsv" --audit-findings "$tmp/audit2.tsv" --json); rc=$?
check "분포 픽스처: rc 0" "$rc" "0"
check "정지 기록: 읽음 5 (답 첨부·게이트 기록 제외, shift/ 포함), 짝 없음 1, 형식 불량 2" \
  "$(j '[.scope.halts_read, .scope.halts_unpaired, .scope.halts_malformed] | join(",")')" "5,1,2"
check "비정상 종단: park 뒤 재진입이 정상 완료한 시도는 정상, park 로 끝남과 크래시는 비정상" \
  "$(sol '| [.abnormal_terminal_share_n, .abnormal_terminal_count] | join(",")')" "6,2"
check "열린 사다리 정지: 정상 완료 시도의 사다리 정지는 들지 않고 park 는 든다 (G3 와 DC5 같은 셈)" \
  "$(sol '| [.ladder_unsettled_per_stage_count, .ladder_unsettled_open_share_count, .ladder_unsettled_per_stage_n, (.ladder_unsettled_open_share * 1000 | round)] | join(",")')" "2,2,6,333"
check "감사 지적: 자기 런 id 보고서 > id 없는 보고서 > 다른 런 id, 런마다 한 번" \
  "$(sol '| [.audit_findings_mean, .audit_findings_max, .audit_findings_mean_n] | join(",")')" "8.5,10,2"
check "감사 지적이 매핑된 런 둘 (매니페스트 없는 런은 아님)" "$(j .scope.runs_audit_mapped)" "2"
out=$(python3 -B "$measure" --runs-root "$tmp/runs-dist" --json); rc=$?
check "감사 지적 파일 없으면 평균은 null, n 0" "$(sol '| [(.audit_findings_mean | tostring), .audit_findings_mean_n] | join(",")')" "null,0"
python3 -B "$measure" --runs-root "$tmp/runs-dist" --audit-findings "$tmp/없음.tsv" --json >/dev/null 2>&1; rc=$?
check "읽을 수 없는 감사 지적 파일은 rc 2" "$rc" "2"

# ---- judgment input procedure (runs-proc) ---------------------------------------
bash "$script_dir/measure-audit-findings.sh" --reports "$tmp/docbase/docs/docs/design-audit" > "$tmp/audit-proc.tsv"; rc=$?
check "감사 지적 추출: rc 0" "$rc" "0"
out=$(python3 -B "$measure" --runs-root "$tmp/runs-proc" --audit-findings "$tmp/audit-proc.tsv" --json); rc=$?
check "판정 입력 절차: 다른 레포의 원장·매니페스트와 문서 디렉터리 아래 보고서로 두 런 매핑" \
  "$(j '[.scope.runs_audit_mapped, .arms["design/solo"].audit_findings_mean, .arms["design/solo"].audit_findings_max] | join(",")')" "2,13.0,22"

# ---- judgment (runs-judge) -------------------------------------------------------
J="$tmp/runs-judge"
verdicts() { jq -r '.items | map(.verdict) | join(",")' <<< "$out"; }
item() { jq -r --arg id "$1" ".items[] | select(.id == \$id) | $2" <<< "$out"; }
out=$(python3 -B "$measure" --runs-root "$J" --judge --window delegation-v2="$tmp/solo.txt" \
  --window discuss-lead="$tmp/disc.txt" --audit-findings "$tmp/audit-judge.tsv" --json); rc=$?
check "판정: rc 0" "$rc" "0"
check "판정: 한 실행이 모든 id 를 표의 차례로" "$(j '.items | map(.id) | join(",")')" \
  "목표1,목표2,목표3-단독,기준1,기준2,기준3,기준4,G1,G2,G3,DC1,DC2,DC3,DC4,DC5"
check "판정: 기준선 없이 낸 판정 값" "$(verdicts)" \
  "넘음,통과,통과,넘음,넘음,통과,통과,산출불가,산출불가,산출불가,통과,통과,산출불가,통과,산출불가"
check "판정 창: 단독 창은 미상 런을 빼고 스테이지 50·반환 위임 60, 토론 창은 적격 5" \
  "$(j '[.windows["delegation-v2"].runs, .windows["delegation-v2"].stages, .windows["delegation-v2"].returned_delegates, .windows["delegation-v2"].sample, .windows["discuss-lead"].stages, .windows["discuss-lead"].sample] | join(",")')" \
  "2,50,60,충족,5,충족"
check "목표 design 행은 두 창의 합집합 (미상 제외)" "$(item 목표1 '"\(.value) \(.n)"')" "75.0 55"
check "기준2 의 n 은 반환 있는 위임 수" "$(item 기준2 '"\(.value) \(.n)"')" "20.0 60"
check "DC4 는 기준선 없으면 문턱 34" "$(item DC4 '"\(.threshold) \(.value)"')" "34 30.0"
check "토론 행 이름에 적격 표시" "$(item DC1 .row)" "design/discuss (적격)"
check "진단 필드는 판정 없이 실린다" "$(j '.diagnostics["design/discuss"].eligible_stages')" "5"
check "토론 스킬 Read 는 판정 항목 없이 진단으로만 실린다" \
  "$(j '[([.items[] | select(.row == "design/discuss (적격)" and (.field | startswith("skill_read")))] | length), .diagnostics["design/discuss"].skill_read_requests_per_stage, .diagnostics["design/discuss"].skill_read_requests_max] | map(tostring) | join(",")')" \
  "0,0.0,0"
out=$(python3 -B "$measure" --runs-root "$J" --judge --window delegation-v2="$tmp/solo.txt" \
  --window discuss-lead="$tmp/disc.txt" --json); rc=$?
check "감사 지적 파일 없으면 DC4 산출불가" "$(item DC4 .verdict)" "산출불가"
out=$(python3 -B "$measure" --runs-root "$J" --judge --window delegation-v2="$tmp/solo.txt" --json); rc=$?
check "창 하나: 목표 design 행은 그 창만 (미상 런의 연쇄는 들지 않는다)" "$(item 목표1 '"\(.value) \(.n) \(.verdict)"')" "0.0 50 통과"
check "--window 없는 변경은 샘플부족" "$(jq -r '[.items[] | select(.change == "discuss-lead") | .verdict] | unique | join(",")' <<< "$out")" "샘플부족"
out=$(python3 -B "$measure" --runs-root "$J" --judge --json); rc=$?
check "창 없음: rc 0, 모든 항목 샘플부족" "$rc,$(jq -r '[.items[].verdict] | unique | join(",")' <<< "$out")" "0,샘플부족"
for day in 2100-01-30:샘플부족 2100-01-31:판정불가; do
  out=$(python3 -B "$measure" --runs-root "$J" --judge --window discuss-lead="$tmp/disc-short.txt" \
    --released discuss-lead=3.50.1@2099-12-01 --as-of "${day%%:*}" --json)
  check "토론 하한 미달, 릴리스 뒤 ${day%%:*}: ${day##*:}" \
    "$(item DC1 .verdict),$(item 기준1 .verdict),$(j '.windows["discuss-lead"].stages')" "${day##*:},샘플부족,1"
done
out=$(python3 -B "$measure" --runs-root "$J" --judge --window discuss-lead="$tmp/disc-short.txt" \
  --released discuss-lead=3.50.1@2099-12-01 --json)
check "--as-of 없으면 판정불가 없음" "$(jq -r '[.items[].verdict] | unique | join(",")' <<< "$out")" "샘플부족"

# ---- baseline file ---------------------------------------------------------------
out=$(python3 -B "$measure" --runs-root "$J" --names-file "$tmp/solo-only.txt" \
  --audit-findings "$tmp/audit-judge.tsv" --baseline-write solo="$tmp/base1.json" --json); rc=$?
check "기준선 쓰기: rc 0 이고 표준 출력은 보통 JSON" "$rc,$(j '.scope.runs')" "0,1"
check "기준선 solo 행은 --json 의 design/solo 행과 같다" \
  "$(jq -c .solo "$tmp/base1.json")" "$(jq -c '.arms["design/solo"]' <<< "$out")"
python3 -B "$measure" --runs-root "$J" --names-file "$tmp/disc.txt" --audit-findings "$tmp/audit-judge.tsv" \
  --baseline-write discuss="$tmp/base1.json" --json >/dev/null
check "둘째 쓰기는 다른 이름 자리를 그대로 둔다" "$(jq -r 'keys_unsorted | join(",")' "$tmp/base1.json")" "solo,discuss"
check "기준선 discuss 행은 적격 시도만" \
  "$(jq -r '.discuss | [.stages, .audit_findings_max, .ladder_unsettled_open_share, .compactions_per_stage] | join(",")' "$tmp/base1.json")" "5,30,0.0,0.2"
python3 -B "$measure" --runs-root "$J" --names-file "$tmp/disc.txt" --audit-findings "$tmp/audit-judge.tsv" \
  --baseline-write discuss="$tmp/base2.json" --json >/dev/null
python3 -B "$measure" --runs-root "$J" --names-file "$tmp/solo-only.txt" --audit-findings "$tmp/audit-judge.tsv" \
  --baseline-write solo="$tmp/base2.json" --json >/dev/null
judged() {
  python3 -B "$measure" --runs-root "$J" --judge --window delegation-v2="$tmp/solo.txt" \
    --window discuss-lead="$tmp/disc.txt" --audit-findings "$tmp/audit-judge.tsv" --baseline "$1" --json | jq -c .items
}
b1=$(judged "$tmp/base1.json"); b2=$(judged "$tmp/base2.json")
check "쓰는 차례가 달라도 --baseline 재판정이 같다" "$b1" "$b2"
out="{\"items\": $b1}"
check "기준선의 식 문턱: G1 max, G2 ×1.2, G3 +0.02, DC3·DC5 max, DC4 기준 최댓값" \
  "$(jq -r '[.items[] | select(.id | test("^(G|DC[345])")) | "\(.id)=\(.threshold)"] | join(",")' <<< "$out")" \
  "G1=0.05,G2=6.0,G3=0.02,DC3=0.2,DC4=30,DC5=0.2"
check "기준선이 있으면 가드와 DC 는 판정된다" \
  "$(jq -r '[.items[] | select(.id | test("^(G|DC)")) | .verdict] | unique | join(",")' <<< "$out")" "통과"
: > "$tmp/base3.json"
python3 -B "$measure" --runs-root "$J" --names-file "$tmp/solo-only.txt" --audit-findings "$tmp/audit-judge.tsv" \
  --baseline-write solo="$tmp/base3.json" --json >/dev/null; rc=$?
check "빈 기준선 파일(mktemp 꼴)은 이름 없는 객체로 읽어 쓴다" \
  "$rc,$(jq -r 'keys_unsorted | join(",")' "$tmp/base3.json"),$(jq -c .solo "$tmp/base3.json")" \
  "0,solo,$(jq -c .solo "$tmp/base1.json")"
printf '[]\n' > "$tmp/base4.json"
python3 -B "$measure" --runs-root "$J" --names-file "$tmp/solo-only.txt" \
  --baseline-write solo="$tmp/base4.json" >/dev/null 2>&1; rc=$?
check "객체가 아닌 기준선 파일은 rc 2 로 거부하고 건드리지 않는다" "$rc,$(cat "$tmp/base4.json")" "2,[]"
python3 -B "$measure" --runs-root "$J" --judge --baseline-write solo="$tmp/x.json" >/dev/null 2>&1; rc=$?
check "--judge 와 --baseline-write 는 함께 쓸 수 없다" "$rc" "2"
python3 -B "$measure" --runs-root "$J" --window delegation-v2="$tmp/solo.txt" >/dev/null 2>&1; rc=$?
check "--judge 없는 --window 는 rc 2" "$rc" "2"
python3 -B "$measure" --runs-root "$J" --baseline-write other="$tmp/x.json" >/dev/null 2>&1; rc=$?
check "모르는 기준선 이름은 rc 2" "$rc" "2"
table=$(python3 -B "$measure" --runs-root "$J" --judge --window delegation-v2="$tmp/solo.txt"); rc=$?
case "$table" in
  *"기준2 | delegation-v2 | design/solo | cold_return_pct | > | 10.0000 | 20.0000 | 60 | 넘음"*) pass "판정 표에 항목 행이 있다" ;;
  *) fail "판정 표에 항목 행이 있다 — $table" ;;
esac

# ---- solo-read-v3 (runs-v3, runs-v3b, runs-v3c) ------------------------------------
out=$(python3 -B "$measure" --runs-root "$tmp/runs-v3c" --json); rc=$?
check "단독 행의 스테이지당 연쇄 요청·연쇄 캐시 읽기" \
  "$rc,$(sol '| [.stages, .chain_requests, .chain_requests_per_stage, .chain_cache_read_tokens, .chain_cache_read_tokens_per_stage] | join(",")')" \
  "0,10,30,3.0,30000,3000.0"
out=$(python3 -B "$measure" --runs-root "$tmp/runs-arms" --json)
check "다른 행에는 두 필드가 없다" \
  "$(j '[(.arms["design/discuss"] | has("chain_requests_per_stage")), (.kinds.design | has("chain_cache_read_tokens_per_stage")), .arms["design/solo"].chain_requests_per_stage] | map(tostring) | join(",")')" \
  "false,false,3.0"
check "기준선 solo 행에도 두 필드가 실린다" \
  "$(jq -r '.solo | [has("chain_requests_per_stage"), has("chain_cache_read_tokens_per_stage")] | map(tostring) | join(",")' "$tmp/base1.json")" \
  "true,true"

# Without solo-read-v3 the judgment carries no trace of it.
out=$(python3 -B "$measure" --runs-root "$J" --judge --window delegation-v2="$tmp/solo.txt" \
  --window discuss-lead="$tmp/disc.txt" --json)
check "solo-read-v3 창 없으면 그 항목·창 키·진단 키가 없다" \
  "$(j '[([.items[] | select(.change == "solo-read-v3")] | length | tostring), (.windows | keys_unsorted | join("/")), (.diagnostics | keys_unsorted | join("/"))] | join(",")')" \
  "0,delegation-v2/discuss-lead,design/design/solo/design/discuss"

V="$tmp/runs-v3"
READ3_IDS="읽기3-목표1,읽기3-목표2,읽기3-보조,읽기3-G1,읽기3-G2,읽기3-G3,읽기3-비용"
r3() { jq -r '[.items[] | select(.change == "solo-read-v3") | '"$1"'] | join(",")' <<< "$out"; }
out=$(python3 -B "$measure" --runs-root "$V" --judge --window solo-read-v3="$tmp/v3-solo.txt" --json); rc=$?
check "solo-read-v3 판정: rc 0, 일곱 id 가 표의 차례로" "$rc,$(r3 .id)" "0,$READ3_IDS"
check "solo-read-v3 판정 값 (기준선 없으면 G1~G3 산출불가)" "$(r3 .verdict)" \
  "통과,통과,넘음,산출불가,산출불가,산출불가,통과"
check "solo-read-v3 값은 그 창의 단독 행에서" "$(r3 '"\(.value)/\(.n)"')" \
  "4.2/50,7200.0/50,100.0/50,0.0/50,null/0,0.0/50,720.0/50"
check "solo-read-v3 창 키와 진단 키" \
  "$(j '[.windows["solo-read-v3"].runs, .windows["solo-read-v3"].stages, .windows["solo-read-v3"].sample, .diagnostics["solo-read-v3"].lead_weighted_cache_units_per_stage] | map(tostring) | join(",")')" \
  "2,50,충족,720.0"
check "solo-read-v3 만 준 판정의 다른 항목은 샘플부족" \
  "$(jq -r '[.items[] | select(.change != "solo-read-v3") | .verdict] | unique | join(",")' <<< "$out")" "샘플부족"
alone=$(python3 -B "$measure" --runs-root "$V" --judge --window delegation-v2="$tmp/v3-short.txt" --json)
out=$(python3 -B "$measure" --runs-root "$V" --judge --window delegation-v2="$tmp/v3-short.txt" \
  --window solo-read-v3="$tmp/v3-solo.txt" --json)
check "두 창: 목표3-단독은 delegation-v2 창, 읽기3-목표1 은 solo-read-v3 창" \
  "$(item 목표3-단독 '"\(.n)"'),$(item 읽기3-목표1 '"\(.value)/\(.n)"')" "20,4.2/50"
keep_old='{items: [.items[] | select(.change != "solo-read-v3")], windows: (.windows | del(.["solo-read-v3"])), diagnostics: (.diagnostics | del(.["solo-read-v3"]))}'
check "solo-read-v3 창을 더해도 다른 항목·창·진단은 그대로" \
  "$(jq -c "$keep_old" <<< "$out")" "$(jq -c '{items, windows, diagnostics}' <<< "$alone")"
check "delegation-v2 단독 판정에는 solo-read-v3 흔적이 없다" \
  "$(jq -r '[([.items[] | select(.change == "solo-read-v3")] | length), (.windows | has("solo-read-v3")), (.diagnostics | has("solo-read-v3"))] | map(tostring) | join(",")' <<< "$alone")" \
  "0,false,false"
out=$(python3 -B "$measure" --runs-root "$V" --judge --window solo-read-v3="$tmp/v3-short.txt" --json)
check "단독 스테이지 50 미만이면 일곱 항목 모두 샘플부족" \
  "$(r3 .verdict | tr ',' '\n' | sort -u | tr '\n' ' ')$(j '.windows["solo-read-v3"].stages')" "샘플부족 20"
table=$(python3 -B "$measure" --runs-root "$V" --judge --window solo-read-v3="$tmp/v3-solo.txt")
case "$table" in
  *"판정 창 solo-read-v3: 목록 $tmp/v3-solo.txt · 런 2 · 스테이지 50"*) pass "판정 표에 solo-read-v3 창 줄이 있다" ;;
  *) fail "판정 표에 solo-read-v3 창 줄이 있다 — $table" ;;
esac

# The window list.
ww() { python3 -B "$measure" --runs-root "$1" --min-plugin-version 3.90.0 --window-write solo-read-v3="$2" 2>"$tmp/ww.err"; }
out=$(ww "$V" "$tmp/w1.txt"); rc=$?
check "창 목록: 정확히 50 에 닿은 런에서 멈추고 동률 시각은 이름 차례" \
  "$rc,$(tr '\n' ' ' < "$tmp/w1.txt")" "0,20991301-aaaa0000 20991301-aaaa0001 20991301-aaaa0002 "
check "창 목록: 표준 출력 한 줄에 런 수·단독 스테이지 합·경로" "$out" \
  "measure-read-chains: 판정 창 목록 solo-read-v3 — 런 3 · 단독 스테이지 50 · $tmp/w1.txt"
check "창 목록: 숫자 started-at 없는 런은 빠지고 그 수를 표준 오류에" \
  "$(cat "$tmp/ww.err")" "measure-read-chains.py: 1 run(s) without a numeric started-at left out"
out=$(python3 -B "$measure" --runs-root "$V" --judge --window solo-read-v3="$tmp/w1.txt" --json)
check "쓴 목록으로 판정한 창 스테이지는 쓴 합과 같다" "$(j '.windows["solo-read-v3"].stages')" "50"
out=$(ww "$tmp/runs-v3b" "$tmp/w2.txt"); rc=$?
check "창 목록: 50 을 넘기는 런은 통째로, 토론·미상 런은 세지 않는다" \
  "$rc,$(tr '\n' ' ' < "$tmp/w2.txt")$(sed -n 's/.*단독 스테이지 \([0-9]*\).*/\1/p' <<< "$out")" \
  "0,20991302-bbbb0001 20991302-bbbb0004 20991302-bbbb0002 60"
out=$(python3 -B "$measure" --runs-root "$tmp/runs-v3b" --judge --window solo-read-v3="$tmp/w2.txt" --json)
check "넘긴 목록으로 판정한 창 스테이지도 쓴 합과 같다" "$(j '.windows["solo-read-v3"].stages')" "60"
out=$(ww "$tmp/runs-v3c" "$tmp/w3.txt"); rc=$?
check "창 목록: 50 미만이면 rc 1, 파일 없음, 합을 표준 오류에" \
  "$rc,$([ -e "$tmp/w3.txt" ] && echo 있음 || echo 없음),$(cat "$tmp/ww.err")" \
  "1,없음,measure-read-chains.py: 10 solo stage(s) in 1 run(s), below 50; $tmp/w3.txt not written"
python3 -B "$measure" --runs-root "$V" --min-plugin-version 9.0.0 --window-write solo-read-v3="$tmp/w4.txt" >/dev/null 2>&1; rc=$?
check "창 목록: 런이 없어도 rc 1, 파일 없음" "$rc,$([ -e "$tmp/w4.txt" ] && echo 있음 || echo 없음)" "1,없음"
for extra in "--judge" "--baseline-write solo=$tmp/wb.json" "--since 2099-01-01" \
             "--max-plugin-version 9.0.0" "--names-file $tmp/v3-solo.txt" "--json" \
             "--window solo-read-v3=$tmp/v3-solo.txt"; do
  # shellcheck disable=SC2086
  python3 -B "$measure" --runs-root "$V" --min-plugin-version 3.90.0 \
    --window-write solo-read-v3="$tmp/w5.txt" $extra >/dev/null 2>&1; rc=$?
  check "창 목록에 $extra 를 더하면 rc 2, 파일 없음" "$rc,$([ -e "$tmp/w5.txt" ] && echo 있음 || echo 없음)" "2,없음"
done
python3 -B "$measure" --runs-root "$V" --min-plugin-version 3.90.0 \
  --window-write delegation-v2="$tmp/w5.txt" >/dev/null 2>&1; rc=$?
check "창 목록의 다른 이름은 rc 2" "$rc,$([ -e "$tmp/w5.txt" ] && echo 있음 || echo 없음)" "2,없음"
python3 -B "$measure" --runs-root "$V" --window-write solo-read-v3="$tmp/w5.txt" >/dev/null 2>&1; rc=$?
check "창 목록은 --min-plugin-version 없으면 rc 2" "$rc,$([ -e "$tmp/w5.txt" ] && echo 있음 || echo 없음)" "2,없음"
python3 -B "$measure" --runs-root "$V" --judge --window other="$tmp/v3-solo.txt" >/dev/null 2>"$tmp/ww.err"; rc=$?
check "모르는 창 이름의 오류는 세 이름을 든다" "$rc,$(grep -c 'delegation-v2=FILE, discuss-lead=FILE or solo-read-v3=FILE' "$tmp/ww.err")" "2,1"

printf '\n%d passed, %d failed\n' "$passed" "$failures"
[ "$failures" -eq 0 ]
