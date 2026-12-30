#!/usr/bin/env python3
"""The driver and the report of measure-run-load.sh.

  drive <key=value…>      play one round of the event script on fixture runs
  check-script <file> [<output>]   refuse a script this driver cannot play, or
                          an earlier output that played another script
  report <key=value…>     add up the rounds and print the TSV

ONE DRIVER PROCESS PER ROUND. It holds one thread per fixture run and starts the
events as its own children, so no interpreter start is mixed into a figure. A
child's CPU is what `os.wait4` gives for it: its own user+sys and that of every
child it reaped.

TWO KINDS OF ROUND. A `count` round puts logging stubs in front of PATH and a
DEBUG trap in every bash (both written by the shell half) and reads the number
of processes: subshell entries plus external commands, a process that goes on to
exec another command counted once. A `cpu` round runs without either and reads
CPU only.

A REPEATED EVENT IS SAMPLED. The script says how often an event happens in the
hour and how many of those are played. A played call's figure is multiplied by
what it stands for; what happens once however often the event repeats (a
refused call, a digest read again, a lane's first tick) is not.

Exit codes of `drive`: 0 measured, 3 the round is to be discarded (the reason is
on standard error), 1 anything else.
"""
import ctypes
import ctypes.util
import glob
import hashlib
import json
import math
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import threading
import time

AXES = [
    ("hook", "훅"), ("exec", "게이트 exec"), ("act", "act"), ("snapshot", "snapshot"),
    ("shift", "교대"), ("watch", "감시"), ("dispatch", "파견"), ("scan", "스캔"),
    ("wait", "대기"), ("daemon", "공용 데몬"), ("other", "미분류"),
]
EVENTS = {"Bash": "런", "원장 행": "런", "교대": "런", "큐 대기": "런", "흐른 시간": "런",
          "파견 틱": "호스트", "센서 틱": "호스트"}
HOUR = 3600.0
STALE = 4  # the gate's exit code for a snapshot digest that is no longer current


class Discard(Exception):
    """The round does not stand: it is thrown away and played once more."""


def say(msg):
    sys.stderr.write("measure-run-load: %s\n" % msg)
    sys.stderr.flush()


def options(argv):
    return dict(a.split("=", 1) for a in argv)


# ---------------------------------------------------------------------------
# The event script
# ---------------------------------------------------------------------------

# How many numbers the argument cell of each event holds, divided by `/`.
ARGS = {"Bash": 1, "원장 행": 1, "교대": 0, "큐 대기": 1, "흐른 시간": 2, "파견 틱": 2, "센서 틱": 2}


def share(total, parts, k):
    """What falls in part `k` when `total` is spread over `parts`."""
    return total * (k + 1) // parts - total * k // parts


def read_script(path):
    """{event: (times in an hour, [the numbers of its argument])}."""
    ev = {}
    with open(path, encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            cells = line.split("\t")
            if len(cells) != 4:
                raise ValueError("%d번째 줄이 네 칸이 아닙니다" % n)
            name, count, unit, arg = cells
            if EVENTS.get(name) != unit:
                raise ValueError("%d번째 줄의 사건이나 단위를 모릅니다 — %s, %s" % (n, name, unit))
            if name in ev:
                raise ValueError("사건이 두 번 나옵니다 — %s" % name)
            if not re.match(r"^[0-9]+(\.[0-9]+)?$" if name == "큐 대기" else r"^[0-9]+$", count):
                raise ValueError("%d번째 줄의 횟수를 읽을 수 없습니다 — %s" % (n, count))
            numbers = [] if arg == "-" else arg.split("/")
            if len(numbers) != ARGS[name] or not all(re.match(r"^[0-9]+$", x) for x in numbers):
                raise ValueError("%d번째 줄의 인자를 읽을 수 없습니다 — %s" % (n, arg))
            ev[name] = (float(count) if name == "큐 대기" else int(count), [int(x) for x in numbers])
    missing = [k for k in EVENTS if k not in ev]
    if missing:
        raise ValueError("빠진 사건이 있습니다 — %s" % ", ".join(missing))
    if min(ev["흐른 시간"][1]) < 1:
        raise ValueError("흐른 시간의 인자는 1 이상입니다")
    for name in ("Bash", "파견 틱", "센서 틱"):
        count, played = ev[name][0], ev[name][1][-1]
        if played > count or (count and not played):
            raise ValueError("%s 의 샘플 수가 횟수와 맞지 않습니다 — %d/%d" % (name, played, count))
        # The first tick stands for itself alone, so the rest need one of their own.
        if name != "Bash" and played == 1 < count:
            raise ValueError("%s 은 첫 틱 말고도 하나 이상 불러야 합니다 — %d/%d" % (name, played, count))
    count, (played,) = ev["Bash"]
    parts = max(1, ev["교대"][0])
    if any(share(count, parts, k) and not share(played, parts, k) for k in range(parts)):
        raise ValueError("Bash 샘플이 교대로 나뉜 구간마다 하나씩 돌아가지 않습니다 — %d/%d" % (played, count))
    return ev


def sample_line(ev):
    """How many calls of each sampled event were played, out of how many."""
    return " · ".join("%s %d/%d" % (title, ev[name][1][-1], ev[name][0]) for name, title in (
        ("Bash", "런마다 Bash"), ("파견 틱", "레인마다 파견 틱"), ("센서 틱", "센서 틱")))


# ---------------------------------------------------------------------------
# The ledger
# ---------------------------------------------------------------------------

def sha(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def fill(ledger, rid, rows):
    """Chain filler rows after the gate's own, until the ledger holds `rows`."""
    with open(ledger, encoding="utf-8") as f:
        text = f.read()
    have, prev = 0, sha("## 실행 " + rid)
    for line in text.split("\n"):
        if line.startswith("- `"):
            have, prev = have + 1, sha(line)
    with open(ledger, "a", encoding="utf-8") as f:
        if text and not text.endswith("\n"):
            f.write("\n")
        for i in range(have + 1, rows + 1):
            row = ("- `자율 승인` | 교대=0 | kind= | 결정=exec | 대상=measure | 세그먼트=S1 | 절단점=커밋"
                   " | 유도 절단점=- | 축2=읽기 | 자격=주변 | 행위자=스테이지 | 등급 출처=표 | 선언=읽기"
                   " | 표지=- | 파괴 출처=- | 도달=- | 유도 도달=- | 식별자 대조=미선언"
                   " | 행위 다이제스트=%s | argv=grep -n filler%d a.txt | 근거=픽스처 채움 행 %d | prev=%s"
                   % (sha("filler-%d" % i), i, i, prev))
            f.write(row + "\n")
            prev = sha(row)


def ledger_count(ledger, *needles):
    try:
        with open(ledger, encoding="utf-8", errors="replace") as f:
            return sum(1 for line in f if line.startswith("- `") and all(n in line for n in needles))
    except OSError:
        return 0


# ---------------------------------------------------------------------------
# CPU of a process that is still alive
# ---------------------------------------------------------------------------

class _RUsage(ctypes.Structure):
    # The head of `struct rusage_info_v2`; the tail is room for what follows.
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(n, ctypes.c_uint64) for n in (
        "user", "system", "pkg_idle_wkups", "interrupt_wkups", "pageins", "wired_size",
        "resident_size", "phys_footprint", "proc_start", "proc_exit",
        "child_user", "child_system")] + [("tail", ctypes.c_uint64 * 64)]


class _Timebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]


_libc = None


def live_cpu_ms(pid):
    """user+sys of a live process and of the children it reaped, or None."""
    global _libc
    if sys.platform == "darwin":
        if _libc is None:
            _libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
        ru, tb = _RUsage(), _Timebase()
        if _libc.proc_pid_rusage(ctypes.c_int(pid), ctypes.c_int(2), ctypes.byref(ru)) != 0:
            return None
        _libc.mach_timebase_info(ctypes.byref(tb))
        ticks = ru.user + ru.system + ru.child_user + ru.child_system
        return ticks * tb.numer / tb.denom / 1e6
    try:
        with open("/proc/%d/stat" % pid) as f:
            v = f.read().rsplit(")", 1)[1].split()
    except (OSError, IndexError):
        return None
    return sum(int(x) for x in v[11:15]) * 1000.0 / os.sysconf("SC_CLK_TCK")


def ps_field(pid, field):
    r = subprocess.run(["/bin/ps", "-ww", "-o", field + "=", "-p", str(pid)], stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, env={"LC_ALL": "C"})
    return " ".join(r.stdout.decode("utf-8", "replace").split())


def start_of(pid):
    return ps_field(pid, "lstart")


def reaper_pid():
    """The process an orphan of this session goes to: 1, or a nearer reaper."""
    r, w = os.pipe()
    child = os.fork()
    if not child:
        middle = os.getpid()
        if not os.fork():
            while os.getppid() == middle:
                time.sleep(0.01)
            os.write(w, b"%d" % os.getppid())
        os._exit(0)
    os.waitpid(child, 0)
    os.close(w)
    got = os.read(r, 32)
    os.close(r)
    return int(got)


def children_of(pid):
    """The pids of a process's children, read without starting a process."""
    global _libc
    if sys.platform == "darwin":
        if _libc is None:
            _libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
        buf = (ctypes.c_int * 16384)()
        got = _libc.proc_listpids(ctypes.c_uint32(6), ctypes.c_uint32(pid), buf, ctypes.sizeof(buf))
        return {p for p in buf[:max(0, got) // ctypes.sizeof(ctypes.c_int)] if p}
    out = set()
    for name in os.listdir("/proc"):
        if name.isdigit():
            try:
                with open("/proc/%s/stat" % name) as f:
                    if int(f.read().rsplit(")", 1)[1].split()[1]) == pid:
                        out.add(int(name))
            except (OSError, IndexError, ValueError):
                pass
    return out


# ---------------------------------------------------------------------------
# Reading a process log of a count round
# ---------------------------------------------------------------------------

def tally(lines, daemon=None):
    """(processes, processes that belong to the daemon) of some log lines."""
    n = d = 0
    for line in lines:
        w = line.split()
        if len(w) < 2 or w[1] not in ("fork", "exec"):
            continue
        if "self" in w[3:]:
            continue
        if daemon is not None and w[1] == "exec" and "ppid=%d" % daemon in w:
            d += 1
        else:
            n += 1
    return n, d


def read_lines(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read().splitlines()
    except OSError:
        return []


# ---------------------------------------------------------------------------
# One round
# ---------------------------------------------------------------------------

class Round:
    def __init__(self, o):
        self.root = o["root"]
        self.plugin = o["plugin"]
        self.n = int(o["runs"])
        self.token = o["token"]
        self.count = o["mode"] == "count"
        self.bash = o["bash"]
        self.trace = o.get("trace") == "1"
        self.ev = read_script(o["script"])
        self.lanes = max(1, self.ev["파견 틱"][1][0])
        self.lock = threading.Lock()
        self.seq = 0
        self.live = {}
        self.stop = False
        self.cost = {a: 0.0 for a, _ in AXES}
        self.copy_cost = 0.0
        self.late = set()
        self.calls = []
        self.daemon = None
        self.reaper = reaper_pid()
        self.loose = {}
        self.env = dict(os.environ)
        if self.count:
            self.env["PATH"] = "%s/stubs:%s" % (self.root, self.env["PATH"])
            self.env["CC_CLAUDE_BIN"] = self.root + "/stubs/claude"
        self.env["BASH_ENV"] = "%s/%s.env.sh" % (self.root, "count" if self.count else "cpu")
        self.runs = [self.run_facts(i) for i in range(1, self.n + 1)]

    def run_facts(self, i):
        rid = "20000101-%s%02x" % (self.token, i)
        wt = "%s/repo/%d" % (self.root, i)
        rd = "%s/state/cc-cmds/run/%s" % (self.root, rid)
        r = {
            "i": i, "id": rid, "wt": wt, "dir": rd, "manifest": wt + "/plan.md",
            "ledger": "%s/docs/pipeline-run/%s.md" % (wt, rid),
            "grant": "%s/docs/pipeline-grant/%s.md" % (wt, rid),
            "copy": rd + "/plugin/cc-cmds", "H": {},
        }
        r["env"] = dict(self.env, CC_PIPELINE_RUN_ID=rid, CC_PIPELINE_RUN_DIR=rd,
                        CC_PIPELINE_MANIFEST=r["manifest"], CC_PIPELINE_LEDGER=r["ledger"],
                        CC_PIPELINE_TARGET="measure",
                        CLAUDE_CONFIG_DIR="%s/home/.claude-a%d" % (self.root, i))
        r["stage"] = dict(r["env"], CC_PIPELINE_SEGMENT="S1", CC_PIPELINE_STAGE_ID="S1#1",
                          CC_PIPELINE_GRANT=r["grant"])
        return r

    # -- children ------------------------------------------------------------

    def sleeper(self):
        """A process that stays, as a seat or an owner does. Its name is a path
        below the scratch root, so that a search for that root finds it."""
        return self.spawn("seat", [self.root + "/seat", "86400"], {}, "/", program="/bin/sleep")[0]

    def spawn(self, axis, argv, env, cwd, stdin=None, program=None):
        """Start a child in its own process group; (Popen, its call record)."""
        with self.lock:
            if self.stop:
                raise Discard("신호로 멈췄습니다")
            self.seq += 1
            base = "%s/log/%s.%05d" % (self.root, axis, self.seq)
            c = {"axis": axis, "log": base + ".log", "out": base + ".out", "err": base + ".err"}
            e = dict(env, CC_SPAWN_LOG=c["log"])
            if axis == "dispatch":
                # The tick's follow-up scan is told apart from the tick itself.
                c["scan"] = base + ".scan"
                e["CC_MEASURE_SCAN_LOG" if self.count else "CC_MEASURE_TIMES"] = c["scan"]
            open(c["log"], "w").close()
            with open(c["out"], "wb") as so, open(c["err"], "wb") as se, \
                    open(stdin or os.devnull, "rb") as si:
                p = subprocess.Popen(argv, executable=program, env=e, cwd=cwd, stdin=si, stdout=so,
                                     stderr=se, start_new_session=True)
            self.live[p.pid] = start_of(p.pid) if axis in ("watch", "seat") else ""
            self.calls.append(c)
        return p, c

    def reap(self, p, c):
        """Wait for a child; its exit code, with its CPU left in the record."""
        _, st, ru = os.wait4(p.pid, 0)
        p.returncode = os.WEXITSTATUS(st) if os.WIFEXITED(st) else -os.WTERMSIG(st)
        c["cpu"] = (ru.ru_utime + ru.ru_stime) * 1000.0
        c["size"] = len(read_lines(c["log"])) if self.count else 0
        with self.lock:
            self.live.pop(p.pid, None)
        return p.returncode

    def call(self, axis, argv, env, cwd, stdin=None, weight=1.0):
        p, c = self.spawn(axis, argv, env, cwd, stdin)
        rc = self.reap(p, c)
        c["weight"] = weight
        return rc, c

    @staticmethod
    def text(path):
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()

    def fail(self, what, rc, c):
        tail = " / ".join(self.text(c["err"]).strip().splitlines()[-6:])
        return Discard("%s 이 종료 %d 로 끝났습니다 — %s" % (what, rc, tail))

    # -- the gate ------------------------------------------------------------

    def keep_digest(self, r, who, c):
        m = re.findall(r"^\[gate-digest\] H=(\S+)", self.text(c["err"]), re.M)
        if m:
            r["H"][who] = m[-1]

    def snapshot(self, r, who, gate=None, axis="snapshot"):
        argv = ["bash", gate or r["copy"] + "/orchestrator/gate.sh", "snapshot",
                "--manifest", r["manifest"], "--fields", "H"]
        rc, c = self.call(axis, argv, r["stage"] if who == "stage" else r["env"], r["wt"])
        m = re.findall(r"^[0-9a-f]{64}\S*", self.text(c["out"]), re.M)
        if rc != 0 or not m:
            raise self.fail("런 %d 의 snapshot" % r["i"], rc, c)
        r["H"][who] = m[-1]
        return c

    def gate(self, r, axis, who, verb, middle, tail, weight=1.0):
        """One gate call with the digest of `who`, read again when it was stale.

        Only the call that passes stands for `weight` calls: how often a digest
        goes stale follows the ledger's other writers, not this event."""
        for _ in range(4):
            if who not in r["H"]:
                self.snapshot(r, who, axis="seat" if axis == "seat" else "snapshot")
            argv = (["bash", r["copy"] + "/orchestrator/gate.sh", verb, "--manifest", r["manifest"],
                     "--target", "measure"] + middle
                    + ["--snapshot-digest", r["H"][who], "--emit-digest",
                       "--rationale", "부하 측정 픽스처", "--"] + tail)
            rc, c = self.call(axis, argv, r["stage"] if who == "stage" else r["env"], r["wt"])
            if rc == STALE:
                del r["H"][who]
                continue
            if rc != 0:
                raise self.fail("런 %d 의 %s" % (r["i"], axis), rc, c)
            c["weight"] = weight
            self.keep_digest(r, who, c)
            return
        raise Discard("런 %d 의 %s 다이제스트가 거듭 낡았습니다" % (r["i"], axis))

    # -- the run's own events ------------------------------------------------

    def open_run(self, r):
        """The first gate call, from the source tree: it makes the run's copy."""
        c = self.snapshot(r, "router", self.plugin + "/orchestrator/gate.sh", "exec")
        c["copy"] = True
        pin = read_lines(r["dir"] + "/plugin-pin")
        named = [x.split("\t", 1)[1] for x in pin if x.startswith("plugin-dir\t")]
        if not named or not os.path.isfile(r["copy"] + "/orchestrator/gate.sh") \
                or os.path.realpath(named[0]) != os.path.realpath(r["copy"]):
            raise Discard("런 %d 의 첫 게이트 호출이 플러그인 사본을 남기지 않았습니다" % r["i"])
        fill(r["ledger"], r["id"], self.ev["원장 행"][1][0])
        r["H"] = {}
        p = self.sleeper()
        r["job"] = (str(p.pid), self.live[p.pid])
        for name, v in (("pid", str(p.pid)), ("start", self.live[p.pid] + "\n")):
            with open("%s/S1.%s" % (r["dir"], name), "w") as f:
                f.write(v)
        r["rows"] = self.rows_of(r)

    @staticmethod
    def rows_of(r):
        return (ledger_count(r["ledger"], "결정=act", "kind=segment"),
                ledger_count(r["ledger"], "`교대 기동`"))

    def bash_event(self, r, hook="hook", entry="exec", weight=1.0):
        gate = r["copy"] + "/orchestrator/gate.sh"
        payload = "%s/tmp/payload.%d" % (self.root, r["i"])
        with open(payload, "w", encoding="utf-8") as f:
            json.dump({"tool_name": "Bash", "tool_use_id": "measure", "cwd": r["wt"],
                       "tool_input": {"command": "%s exec --manifest %s -- true"
                                      % (gate, r["manifest"])}}, f)
        rc, c = self.call(hook, ["bash", r["copy"] + "/hooks/gate-pretool.sh", "--run-dir", r["dir"],
                                   "--gate", gate, "--ledger", r["ledger"], "--grant", r["grant"],
                                   "--manifest", r["manifest"]], r["stage"], r["wt"], payload, weight)
        if rc != 0 or '"allow"' not in self.text(c["out"]):
            raise self.fail("런 %d 의 훅" % r["i"], rc, c)
        self.gate(r, entry, "stage", "exec",
                  ["--segment", "S1", "--cutpoint", "커밋", "--surface", "읽기"], ["true"], weight)

    def shift_event(self, r, axis="shift"):
        self.gate(r, axis, "router", "act",
                  ["--kind", "router-shift", "--cutpoint", "커밋", "--surface", "워크트리쓰기"],
                  ["상한", "-p", "/cc-cmds:autopilot-router-shift " + r["manifest"]])

    def act_event(self, r, axis="act"):
        self.gate(r, axis, "router", "act",
                  ["--kind", "segment", "--segment", "S1", "--cutpoint", "커밋", "--surface", "읽기"],
                  ["워크트리=" + r["wt"], "상태=실행중", "선행=없음"])

    def play_run(self, r):
        shifts, acts, (bashes, (played,)) = self.ev["교대"][0], self.ev["원장 행"][0], self.ev["Bash"]
        part = max(1, shifts)
        for k in range(part):
            if shifts:
                self.snapshot(r, "router")
                self.shift_event(r)
            for _ in range(share(acts, part, k)):
                self.act_event(r)
            for _ in range(share(played, part, k)):
                self.bash_event(r, weight=bashes / played)

    def each_run(self, fn):
        """fn(run) in one thread per run, all at once; the first refusal wins."""
        bad = []

        def go(r):
            try:
                fn(r)
            except Exception as e:  # noqa: BLE001 — every failure ends the round
                bad.append(e if isinstance(e, Discard) else Discard("%s: %s" % (type(e).__name__, e)))
        ts = [threading.Thread(target=go, args=(r,), daemon=True) for r in self.runs]
        for t in ts:
            t.start()
        for t in ts:
            t.join()
        if bad:
            raise bad[0]

    def finished_runs(self):
        """How many runs hold every ledger row the script asked for."""
        want = (self.ev["원장 행"][0], self.ev["교대"][0])
        return sum(1 for r in self.runs
                   if tuple(b - a for a, b in zip(r["rows"], self.rows_of(r))) == want)

    # -- the host's ticks ----------------------------------------------------

    def write_usage(self):
        now, rows = int(time.time()), []
        for i in range(1, max(self.n, self.lanes) + 1):
            win = {"utilization": 0.1, "observed_at_epoch": now - 10, "source": "tracker"}
            rows.append({"id": "a%d" % i, "config_dir": "%s/home/.claude-a%d" % (self.root, i),
                         "org_hash": "org-a%d" % i, "login": "ok", "status": "ok",
                         "windows": {"five_hour": dict(win, resets_at_epoch=now + 7200),
                                     "seven_day": dict(win, resets_at_epoch=now + 86400)}})
        path = self.root + "/state/cc-lane/usage.json"
        with open(path + ".tmp", "w") as f:
            json.dump({"schema": "cc-lane-usage v1", "written_at_epoch": now - 10,
                       "publish_interval_s": 60, "accounts": rows}, f)
        os.rename(path + ".tmp", path)

    def age_state(self, secs):
        """Let `secs` pass for the dispatcher's own files.

        The ticks of an hour are played back to back, and a cache that is good
        for two minutes would then serve all of them. So every time those files
        hold, and their modification time, is moved back by the gap the hour
        would have had. No tick is told a false clock.
        """
        now = time.time()

        def epoch(m):
            v = int(m.group(0))
            return str(v - secs) if abs(v - now) < 90000 else m.group(0)

        def iso(m):
            t = time.strptime(m.group(0), "%Y-%m-%dT%H:%M:%SZ")
            v = time.mktime(t) - time.timezone
            if abs(v - now) >= 90000:
                return m.group(0)
            return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(v - secs))
        for d, _, names in os.walk(self.root + "/pace"):
            for name in names:
                p = os.path.join(d, name)
                try:
                    st = os.stat(p)
                    if st.st_size < 4 << 20:
                        with open(p, encoding="utf-8", errors="surrogateescape") as f:
                            old = f.read()
                        new = re.sub(r"\b[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z", iso, old)
                        new = re.sub(r"(?<![0-9A-Za-z.-])[0-9]{10}(?![0-9A-Za-z])", epoch, new)
                        if new != old:
                            with open(p, "w", encoding="utf-8", errors="surrogateescape") as f:
                                f.write(new)
                    os.utime(p, (st.st_atime - secs, st.st_mtime - secs))
                except OSError:
                    pass

    def play_host(self):
        """The ticks from the hour's start on, without a gap: a sample taken
        here and there would find every cache out of date. The first tick finds
        them empty, so it stands for itself alone."""
        per_lane, (_, played) = self.ev["파견 틱"]
        sensors, (every, seen) = self.ev["센서 틱"]
        ticks = [(k * every, "sensor", "", (sensors - 1) / (seen - 1) if k else 1.0) for k in range(seen)]
        for lane in range(self.lanes):
            for k in range(played):
                gap = HOUR / per_lane
                ticks.append((k * gap + lane * gap / self.lanes, "dispatch", "a%d" % (lane + 1),
                              (per_lane - 1) / (played - 1) if k else 1.0))
        ticks.sort()
        at, real = 0.0, time.time()
        fleet = self.plugin + "/orchestrator/fleet.sh"
        for due, verb, lane, weight in ticks:
            gap = int(due - at - (time.time() - real))
            if gap > 0:
                self.age_state(gap)
            at, real = due, time.time()
            self.write_usage()
            rc, c = self.call("dispatch", ["bash", fleet, verb] + ([lane] if lane else []),
                              self.env, self.root + "/home", weight=weight)
            c["what"] = " ".join(x for x in (verb, lane) if x)
            if rc != 0:
                raise self.fail("fleet.sh %s %s" % (verb, lane), rc, c)

    # -- the queue -----------------------------------------------------------

    def play_wait(self):
        times, (secs,) = self.ev["큐 대기"]
        if not times:
            return
        hostq = self.plugin + "/hostq/hostq.sh"
        keys = ["measure:%d" % r["i"] for r in self.runs]
        owner = self.sleeper()
        quiet = dict(self.env, BASH_ENV="", PATH=os.environ["PATH"])
        opts = ["--kind", "무인", "--weight", "1", "--device"]
        rc, c = self.call("seat", ["bash", hostq, "acquire", "--owner-pid", str(owner.pid)]
                          + opts + [",".join(keys)], quiet, "/")
        if rc != 0:
            raise self.fail("앞 리스 잡기", rc, c)
        due = time.time() + secs

        def one(r):
            p, c = self.spawn("wait", ["bash", hostq, "run"] + opts + [keys[r["i"] - 1], "--", "true"],
                              r["stage"], r["wt"])
            c["weight"] = times
            rc = self.reap(p, c)
            if rc != 0 or time.time() < due:
                raise self.fail("런 %d 의 큐 대기" % r["i"], rc, c)
        gone = []

        def release():
            time.sleep(max(0, due - time.time()))
            gone.append(self.call("seat", ["bash", hostq, "release", "--owner-pid", str(owner.pid)],
                                  quiet, "/")[0])
        t = threading.Thread(target=release, daemon=True)
        t.start()
        self.each_run(one)
        t.join()
        if gone != [0]:
            raise Discard("앞 리스를 놓지 못했습니다")

    def play_shared(self):
        """The host's ticks, with the wait in the queue going on beside them.

        A wait is mostly elapsed time, and every call keeps a log and a CPU
        figure of its own, so neither is in the other's."""
        bad = []

        def wait():
            try:
                self.play_wait()
            except Exception as e:  # noqa: BLE001 — every failure ends the round
                bad.append(e if isinstance(e, Discard) else Discard("%s: %s" % (type(e).__name__, e)))
        t = threading.Thread(target=wait, daemon=True)
        t.start()
        self.play_host()
        t.join()
        if bad:
            raise bad[0]

    # -- elapsed time --------------------------------------------------------

    def observer(self, r, verb, timeout=60):
        py = r["copy"] + "/orchestrator/observer.py"
        if not os.path.isfile(py):
            return
        subprocess.run([sys.executable, py, verb], env=dict(self.env, BASH_ENV="", PATH=os.environ["PATH"]),
                       cwd="/", stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=timeout)

    def watch_loose(self, over):
        """Keep the CPU of every fixture process that has left its parent.

        Nobody this driver knows reaps such a process, so what it used is read
        while it lives and the last reading stands; what it did in its last
        twentieth of a second is missing."""
        old, asked = children_of(self.reaper), {}
        while not over.wait(0.05):
            now = children_of(self.reaper)
            old &= now
            for pid in now - old:
                if pid not in self.loose:
                    if self.root not in ps_field(pid, "command"):
                        # Asked again: it may not have come to its own command yet.
                        asked[pid] = asked.get(pid, 0) + 1
                        if asked[pid] >= 10:
                            old.add(pid)
                        continue
                    self.loose[pid] = 0.0
                self.loose[pid] = max(self.loose[pid], live_cpu_ms(pid) or 0.0)

    def shared_cpu(self):
        """CPU ms so far of the observer daemon and of what it let go of."""
        own = (live_cpu_ms(self.daemon) or 0.0) if self.daemon else 0.0
        return own + sum(v for pid, v in list(self.loose.items()) if pid != self.daemon)

    def daemon_pid(self):
        for line in read_lines(self.root + "/state/cc-cmds/observer/observer.pid")[:1]:
            if line.strip().isdigit():
                return int(line)
        return None

    @staticmethod
    def beat(r):
        try:
            st = os.stat(r["dir"] + "/watch.heartbeat")
            return (st.st_mtime_ns, st.st_ino)
        except OSError:
            return None

    def play_time(self):
        # What an earlier event left running is not part of this window.
        self.observer(self.runs[0], "stop")
        over, bad = threading.Event(), []

        def loose():
            try:
                self.watch_loose(over)
            except Exception as e:  # noqa: BLE001 — every failure ends the round
                bad.append(e)
        t = threading.Thread(target=loose, daemon=True)
        if not self.count:
            t.start()
        try:
            self.play_window()
        finally:
            over.set()
        self.end_watch()
        if bad:
            raise Discard("떼어 낸 프로세스의 CPU 를 읽지 못했습니다 — %s: %s" % (type(bad[0]).__name__, bad[0]))

    def play_window(self):
        laps, interval = self.ev["흐른 시간"][1]
        for r in self.runs:
            r["beat0"] = self.beat(r)
            r["watchers"], r["first"] = [], None
        dlog = self.root + "/log/daemon.log"
        lead = len(read_lines(dlog))

        def begin(r):
            o = r["copy"] + "/orchestrator/"
            both = ["--run-dir", r["dir"], "--ledger", r["ledger"], "--interval", str(interval)]
            for argv in (["bash", o + "watch.sh"] + both + ["--stall", "1200", "--after-stage", "120",
                                                            "--run-open", "300", "--silence", "300"],
                         ["bash", o + "checks.sh"] + both + ["--manifest", r["manifest"]],
                         ["bash", o + "feed.sh"] + both):
                r["watchers"].append(self.spawn("watch", argv, r["env"], r["wt"]))
            # A run started on a lane also has the child that reads master for
            # as long as the run's job lives; the job here is the run's sleeper.
            # A tree from before that child has none; the table says how many
            # were started and how many ended, so that a missing one shows.
            if "master-watch)" in self.text(o + "fleet.sh"):
                p, c = self.spawn("watch", ["bash", o + "fleet.sh", "master-watch", "a%d" % r["i"]]
                                  + list(r["job"]), r["env"], r["wt"])
                c["master"] = True
                r["watchers"].append((p, c))
        self.each_run(begin)

        def gather(r):
            """Process logs and CPU of a run's watchers as they stand now."""
            procs, cpu = [], []
            for p, c in r["watchers"]:
                procs.append(read_lines(c["log"]) if self.count else [])
                if "cpu" not in c:
                    # Read before the reaping: a zombie still answers.
                    v = live_cpu_ms(p.pid)
                    if v is not None:
                        c["seen"] = v
                    pid, st, ru = os.wait4(p.pid, os.WNOHANG)
                    if pid:
                        p.returncode = st
                        c["cpu"] = (ru.ru_utime + ru.ru_stime) * 1000.0
                        with self.lock:
                            self.live.pop(p.pid, None)
                        if st and "master" in c:
                            raise self.fail("런 %d 의 master 관측 자식" % r["i"], os.WEXITSTATUS(st), c)
                cpu.append(c.get("cpu", c.get("seen", 0.0)))
            return procs, cpu

        limit = time.time() + 240 + 10 * interval
        while any(r["first"] is None for r in self.runs):
            if time.time() > limit or self.stop:
                raise Discard("감시의 첫 심박이 오지 않은 런이 있습니다 — 런 %s" % ", ".join(
                    str(r["i"]) for r in self.runs if r["first"] is None))
            for r in self.runs:
                if r["first"] is None and self.beat(r) != r["beat0"]:
                    r["first"] = gather(r)
            time.sleep(0.05)
        lead_dlog = len(read_lines(dlog))
        self.daemon = self.daemon_pid()
        lead_dcpu = self.shared_cpu()

        # A watcher looks again when its run changes, so the runs go on writing
        # rows while they are watched, as far apart as the hour's rows are and
        # at most one interval. What the calls cost themselves is already in the
        # figures. The window opens and closes halfway between two of them, at a
        # beat.
        #
        # A watcher holds back on the row of a Bash call and not on the rows of
        # an act or a shift, so those are mixed in: one in every `every` calls,
        # as near to the hour's share as a whole number comes. The window is a
        # multiple of that many calls, so it holds the same share wherever it
        # opens. Act and shift take turns as often as the hour has each, over
        # the runs together: the window of one run may hold acts alone.
        acts, shifts = self.ev["원장 행"][0], self.ev["교대"][0]
        loud, rows = acts + shifts, acts + shifts + self.ev["Bash"][0]
        every = max(1, round(rows / loud)) if loud else 1
        gap = min(HOUR / rows, interval) if rows else interval
        held = math.ceil(math.ceil(laps * interval / gap) / every) * every
        begun, over, failed = time.monotonic(), threading.Event(), []

        def go_on(r):
            due, k = begun + gap * (r["i"] - 1) / self.n, r["i"]
            while rows and not over.wait(max(0.0, due - time.monotonic())):
                if not loud or k % every:
                    self.bash_event(r, "seat", "seat")
                elif share(shifts, loud, (k // every + r["i"]) % loud):
                    self.shift_event(r, "seat")
                else:
                    self.act_event(r, "seat")
                due, k = max(due + gap, time.monotonic()), k + 1

        def events():
            try:
                self.each_run(go_on)
            except Discard as e:
                failed.append(e)

        def edge(due):
            """Wait for the first beat after `due`; how many beats went by."""
            limit = due + 240 + 10 * interval
            beats, last = 0, self.beat(self.runs[0])
            while True:
                if failed:
                    raise failed[0]
                if time.monotonic() > limit or self.stop:
                    raise Discard("감시 심박이 멈췄습니다")
                now = self.beat(self.runs[0])
                if now != last:
                    beats, last = beats + 1, now
                    if time.monotonic() >= due:
                        return beats
                time.sleep(0.02)

        def mark():
            return (time.monotonic(), [gather(r) for r in self.runs], len(read_lines(dlog)),
                    self.shared_cpu())
        t = threading.Thread(target=events, daemon=True)
        t.start()
        try:
            edge(begun + 1.5 * gap)
            t0, w0, d0, c0 = mark()
            self.beats = edge(t0 + held * gap)
            t1, w1, d1, c1 = mark()
        finally:
            over.set()
            t.join()
        if failed:
            raise failed[0]
        if self.daemon_pid() != self.daemon:
            raise Discard("창 안에서 관측 데몬이 바뀌었습니다")
        self.window = t1 - t0
        k = HOUR / self.window
        whole = read_lines(dlog)
        total, daemon = 0.0, lead_dcpu + (c1 - c0) * k
        if self.count:
            daemon = tally(whole[lead:lead_dlog])[0] + tally(whole[d0:d1])[0] * k
        for r, a, z in zip(self.runs, w0, w1):
            for i, (_, c) in enumerate(r["watchers"]):
                # One that ended handed its work on: what it did, it did once.
                ended = "cpu" in c
                if self.count:
                    parts = [(z[0][i], 1)] if ended else [(r["first"][0][i], 1), (z[0][i][len(a[0][i]):], k)]
                    for lines, times in parts:
                        own, his = tally(lines, self.daemon)
                        total += own * times
                        daemon += his * times
                else:
                    total += c["cpu"] if ended else r["first"][1][i] + (z[1][i] - a[1][i]) * k
        self.cost["watch"], self.cost["daemon"] = total, daemon
        masters = [c for r in self.runs for _, c in r["watchers"] if "master" in c]
        self.masters = [len(masters), sum(1 for c in masters if "cpu" in c)]

    def end_watch(self):
        self.observer(self.runs[0], "stop")
        for r in self.runs:
            for p, c in r.get("watchers", []):
                if "cpu" not in c:
                    self.kill(p.pid)
                    os.wait4(p.pid, 0)
                    c["cpu"] = 0.0

    # -- the end -------------------------------------------------------------

    def kill(self, pid):
        """End a process group this driver started, if it is still that one."""
        with self.lock:
            was = self.live.pop(pid, None)
        if was is not None:
            self.end_group(pid, was)

    @staticmethod
    def end_group(pid, was):
        if was and start_of(pid) != was:
            return
        try:
            os.killpg(pid, signal.SIGKILL)
        except OSError:
            pass

    def close(self):
        """End everything this driver started. No wait in here is without an end:
        a start that hangs with the lock in its hand must not hold it back."""
        self.stop = True
        held = self.lock.acquire(timeout=5)
        live, self.live = self.live, {}
        if held:
            self.lock.release()
        try:
            self.observer(self.runs[0], "stop", 10)
        except (OSError, subprocess.SubprocessError):
            pass
        for pid, was in live.copy().items():
            self.end_group(pid, was)

    def add_up(self):
        """Every call into its axis; what each one was goes to `played`."""
        self.played = []
        for c in self.calls:
            if c["axis"] in ("seat", "watch") or "weight" not in c:
                continue
            w, scan = c["weight"], 0.0
            if self.count:
                lines = read_lines(c["log"])
                v = tally(lines)[0]
                self.late.update((c["log"], x.split()[0]) for x in lines[c["size"]:] if x.split())
                if "scan" in c:
                    scan = tally(read_lines(c["scan"]))[0]
            else:
                v = c["cpu"]
                if "scan" in c:
                    scan = self.scan_times(c["scan"])
                    v = max(0.0, v - scan)
            self.cost[c["axis"]] += v * w
            self.cost["scan"] += scan * w
            self.played.append({"axis": c["axis"], "what": c.get("what", ""), "weight": w,
                                "value": v, "scan": scan})
            if c.get("copy"):
                self.copy_cost += v
        if self.count:
            for axis in ("scan", "other"):
                self.cost[axis] += tally(read_lines("%s/log/%s.log" % (self.root, axis)))[0]

    @staticmethod
    def scan_times(path):
        """The CPU ms of the `times` children lines a scan left behind."""
        total = 0.0
        for line in read_lines(path)[1::2]:
            for m, s in re.findall(r"([0-9]+)m([0-9.]+)s", line):
                total += (int(m) * 60 + float(s)) * 1000.0
        return total

    def load_path(self):
        """Which files a gate call of the run's copy reads: the copy's own, or
        ones the source tree does not have, which is a prepared load set.

        bash 3.2 cuts an expanded PS4 at about a hundred characters, so the
        path is written from the run directory on; a file outside it stays
        absolute and is passed over."""
        r = self.runs[0]
        out = self.root + "/tmp/trace"
        with open(out, "wb") as f:
            subprocess.run([self.bash, r["copy"] + "/orchestrator/gate.sh", "snapshot", "--manifest",
                            r["manifest"], "--fields", "H"],
                           env=dict(r["stage"], BASH_ENV="", PATH=os.environ["PATH"], SHELLOPTS="xtrace",
                                    CC_MEASURE_RUN_DIR=r["dir"],
                                    PS4="+@@${BASH_SOURCE[0]#$CC_MEASURE_RUN_DIR/}@@ "),
                           cwd=r["wt"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=f)
        seen = set()
        with open(out, "rb") as f:
            for line in f:
                m = re.match(rb"\++@@([^/@].*?)@@ ", line)
                if m:
                    seen.add(m.group(1).decode("utf-8", "replace"))
        os.unlink(out)
        if not seen:
            raise Discard("사본 게이트가 읽은 파일을 알아내지 못했습니다")
        copy = os.path.relpath(r["copy"], r["dir"]) + "/"
        for p in seen:
            if not p.startswith(copy) or not os.path.exists(self.plugin + "/" + p[len(copy):]):
                return "세트"
        return "원본"

    def play(self):
        self.each_run(self.open_run)
        self.each_run(self.play_run)
        self.play_shared()
        done = self.finished_runs()
        if done != self.n:
            raise Discard("대본을 끝까지 마친 런이 %d개로 %d개와 다릅니다" % (done, self.n))
        self.play_time()
        self.add_up()
        misses = len(read_lines(self.root + "/log/gh-miss"))
        if misses:
            say("응답이 없는 gh 호출 %d번" % misses)
        return {"runs": self.n, "cost": self.cost, "copy": self.copy_cost, "late": len(self.late),
                "window": self.window, "beats": self.beats, "masters": self.masters,
                "load": self.load_path() if self.trace else "", "played": self.played}


def drive(argv):
    o = options(argv)
    os.nice(10)
    # The round is played beside the main thread, which only waits: a handler
    # runs in the main thread, and one that cleaned up by itself would wait for
    # a lock the very code it interrupted holds. So it notes the signal, and the
    # cleaning up is done out here.
    caught, end = [], {}
    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(s, lambda sig, _: caught.append(sig))
    r = Round(o)

    def play():
        try:
            end["res"] = r.play()
        except BaseException as e:  # noqa: BLE001 — told apart below
            end["bad"] = e
    t = threading.Thread(target=play, daemon=True)
    t.start()
    while t.is_alive() and not caught:
        t.join(0.2)
    r.close()
    if caught:
        # Threads that wait for a child do not hold the end back.
        os._exit(128 + caught[0])
    if isinstance(end.get("bad"), Discard):
        say("런 %d개 회차를 버립니다 — %s" % (r.n, end["bad"]))
        return 3
    if "bad" in end:
        raise end["bad"]
    res = end["res"]
    res["discarded"] = int(o["discarded"])
    with open(o["out"], "w") as f:
        json.dump(res, f)
    return 0


# ---------------------------------------------------------------------------
# The report
# ---------------------------------------------------------------------------

def num(v):
    s = "%.1f" % v
    return s[:-2] if s.endswith(".0") else s


def read_result(path):
    """(event script sha256, {(runs, axis): (per-run processes, per-run ms)}).

    A row without a value is left out, as if the output did not have it."""
    head, rows = "", {}
    for line in read_lines(path):
        if line.startswith("# 대본 sha256\t"):
            head = line.split("\t")[1]
        cells = line.split("\t")
        if len(cells) >= 6 and cells[0].isdigit() and "-" not in cells[2:6]:
            rows[cells[0], cells[1]] = (float(cells[3]), float(cells[5]))
    return head, rows


def ratio(now, was):
    return "-" if not was else "%.3f" % (now / was)


def report(argv):
    o = options(argv)
    old = None
    if o.get("compare"):
        old = read_result(o["compare"])[1]
    missing = dict(x.split(":") for x in o["missing"].split(",") if x)
    kinds = {"count": "프로세스 수", "cpu": "CPU"}
    # A run count without a value ended on a round that was discarded twice.
    table, windows, masters, copies, late, load, discarded = [], [], [], [], [], "", 2 * len(missing)
    for n in o["runs"].split(","):
        got = {}
        for mode in ("count", "cpu"):
            got[mode] = []
            for p in sorted(glob.glob("%s/%s.%s.*.json" % (o["dir"], n, mode))):
                with open(p) as f:
                    got[mode].append(json.load(f))
        load = load or "".join(x["load"] for x in got["count"][:1])
        discarded += sum(x["discarded"] for m in got for x in got[m])
        if n in missing:
            table += [[n, name] + ["-"] * (4 if old is None else 6) for _, name in AXES + [("", "합계")]]
            continue
        med = {m: {a: statistics.median(x["cost"][a] for x in got[m]) for a, _ in AXES} for m in got}
        rows = [(name, med["count"][a], med["cpu"][a]) for a, name in AXES]
        rows.append(("합계", sum(x[1] for x in rows), sum(x[2] for x in rows)))
        for name, c, ms in rows:
            cells = [n, name, num(c), num(c / int(n)), num(ms), num(ms / int(n))]
            if old is not None:
                was = old.get((n, name))
                cells += ["-", "-"] if was is None else [ratio(c / int(n), was[0]), ratio(ms / int(n), was[1])]
            table.append(cells)
        for m in ("count", "cpu"):
            w = statistics.median(x["window"] for x in got[m])
            windows.append("%s개 %s %.1f초×%.1f · 심박 %s번" % (
                n, kinds[m], w, HOUR / w,
                num(statistics.median(x["beats"] for x in got[m]))))
        seen = [x["masters"] for m in got for x in got[m]]
        masters.append("%s개 재생 %d · 먼저 끝남 %d" % (n, min(x[0] for x in seen), max(x[1] for x in seen)))
        copies.append("%s개 프로세스 %s · CPU %s ms" % (
            n, num(statistics.median(x["copy"] for x in got["count"])),
            num(statistics.median(x["copy"] for x in got["cpu"]))))
        late.append("%s개 %s" % (n, num(statistics.median(x["late"] for x in got["count"]))))
    print("# 커밋\t" + o["commit"])
    print("# 대본 sha256\t" + o["script_sha"])
    print("# 회차 수\t" + o["rounds"])
    print("# 버린 회차\t%d" % discarded)
    print("# 값 없는 런 수\t" + (" / ".join("%s개 %s" % (n, kinds[m]) for n, m in missing.items()) or "없음"))
    print("# 이어받은 회차\t" + o["resumed"])
    print("# 샘플\t" + sample_line(read_script(o["script"])))
    print("# 큐 잠금 상한\t%s초" % o["lock_secs"])
    print("# 로드 평균\t시작 %s · 끝 %s" % (o["load_start"], o["load_end"]))
    print("# bash 버전\t" + o["bash_version"])
    print("# 적재 경로\t" + load)
    print("# 창\t" + " / ".join(windows))
    print("# master 관측 자식\t" + " / ".join(masters))
    print("# 사본 비용\t" + " / ".join(copies))
    print("# 떨어진 프로세스\t" + " / ".join(late))
    head = ["런 수", "축", "프로세스 총합", "런당 프로세스", "CPU ms 총합", "런당 CPU ms"]
    print("\t".join(head + (["프로세스 비율", "CPU 비율"] if old is not None else [])))
    for cells in table:
        print("\t".join(cells))
    return 0


def main(argv):
    verb, rest = argv[0], argv[1:]
    if verb == "drive":
        return drive(rest)
    if verb == "report":
        return report(rest)
    if verb == "check-script":
        try:
            read_script(rest[0])
        except (OSError, UnicodeDecodeError, ValueError) as e:
            say("대본을 쓸 수 없습니다 — %s" % e)
            return 2
        if len(rest) > 1:
            with open(rest[0], "rb") as f:
                now = hashlib.sha256(f.read()).hexdigest()
            was = read_result(rest[1])[0]
            if was != now:
                say("견줄 파일의 대본이 다릅니다 — %s 와 %s" % (was or "(없음)", now))
                return 2
        return 0
    say("알 수 없는 동작: " + verb)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
