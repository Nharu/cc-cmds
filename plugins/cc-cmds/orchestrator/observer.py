"""observer.py — the resident observer: one process that watches every adopted run.

    python3 observer.py ensure [--sl-session <sid> --sl-script <path> --sl-transcript <path>]
                               [--pane-session <sid> --pane-script <path> --pane-index <path>]
                                     start the observer unless one of ours is up
    python3 observer.py status       one line: off | absent | hung | running
    python3 observer.py stop         stop the recorded observer, identity checked
    python3 observer.py adopt --run-dir <RUN_DIR> --job <job> -- <the job's own arguments...>
                                     hand one job of one run to the observer; 0 only
                                     when the observer wrote its pid into the job's pid file
    python3 observer.py serve [<epoch>]
                                     the observer itself; started by `ensure` only,
                                     with the time of the last heartbeat before it

THE LIFECYCLE IS `dashboard.py`'S. A record file written through a temporary
file and a rename, a lock directory with a holder pid and fingerprint, a judge
that answers `ours`, `hung` or `none`, and an `ensure` that replaces a live
observer only when its own plugin version is the higher one. Beside the record
sits `observer.pid`, the bare pid on one line, so that a shell can read it with
the `read` builtin; and `heartbeat`, which every pass rewrites with the epoch
of that pass, so that a stopped observer is told from a live one by age alone —
by its mtime here, and by its one line in a shell that has no `stat` builtin.

WHAT THE OBSERVER LOOKS AT IS VERSION-FREE. File mtimes and sizes and whether a
pid answers mean the same thing to every plugin version, so one observer can
watch runs pinned at several. Every judgement is made by the run's own pinned
scripts, which a job module calls through `ctx.call`.

A JOB MODULE is `observer_<job>.py` beside this file. It names its `JOB` and its
`PID_FILE`, and defines `probes(run)` and `tick(ctx, run, changed, now)`. It may
define `batch(ctx, runs, now)`, `CALL_TIMEOUT_S`, and `accepts(run)`: a reason
the job cannot be taken for that run, or None. A module without `accepts` takes
every run that carries the protocol mark.

WHO WRITES WHAT. The observer writes its own state directory, the `observer.*`
files and the adopted jobs' pid files inside an adopted run, and the usage mark
`observer.code-inuse` of the pinned copy it runs from. It never writes a
ledger, a halt record, an approval sidecar, `pipeline-grant` or `pipeline-run`,
and it never calls a notifier or `notify-run.sh`.

`ensure` ALWAYS EXITS 0. It is called from the status line and the run pane on
a render, and from a watcher that is about to delegate; none of them may fail
because the observer could not start.

Python 3.9 standard library only.
"""

import sys

sys.dont_write_bytecode = True

import errno  # noqa: E402
import fcntl  # noqa: E402
import glob  # noqa: E402
import importlib.util  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402
import secrets  # noqa: E402
import shutil  # noqa: E402
import signal  # noqa: E402
import stat  # noqa: E402
import struct  # noqa: E402
import subprocess  # noqa: E402
import termios  # noqa: E402
import threading  # noqa: E402
import time  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
CODE_ROOT = os.path.dirname(HERE)

SCHEMA = 1
PROTOCOL = "observer-protocol 1"
LOCK_ORPHAN_S = 10
STOP_WAIT_S = 5.0
ADOPT_WAIT_S = 10.0
ADOPT_POLL_S = 0.2
CHILD_LIMIT = 4
BATCH_DEFER_LOG_S = 60.0
CHILD_TIMEOUT_S = 10.0
# The most a job module may raise its own call limit to with `CALL_TIMEOUT_S`.
CHILD_TIMEOUT_MAX_S = 30.0
TICK_DEFER_LOG_S = 60.0
LOG_CAP = 1 << 20
DEFAULT_PERIOD = 2.0
DEFAULT_GRACE = 300.0
DEFAULT_HUNG_AFTER = 30.0
SUPERSEDE_AFTER_S = 5.0
FAILED_RETRY_S = 10.0

RID_RE = re.compile(r"^[0-9]{8}-[0-9a-f]{8}$")
SID_RE = re.compile(r"^[A-Za-z0-9._-]+$")
JOB_RE = re.compile(r"^[a-z]+$")
MODULE_RE = re.compile(r"^observer_([a-z]+)\.py$")
SCRIPT_RE = re.compile(r"^[a-z][a-z0-9_-]*\.sh$")

# The watcher's own probe set (`WATCH_PROBES` in watch.sh), as the observer reads
# it. `LEDGER` is the file `ledger-path` names; a trailing `/` is a directory
# whose listing is compared.
BASE_PROBES = ("LEDGER", "halt/", "halt/shift/", "started-at", "done", "ends-on-done",
               "shift.live", "relay.live", "*.pid", "*.sup", "*.waiting", "*.sup.start",
               "*.pid.settling*", "apply/*.launch", "apply/*.sup", "apply/*.sup.start",
               "apply/*.sup.self", "apply/*.sup.self.start")
# Written by the delegated jobs and by the observer itself on every pass, so they
# are never a change: passed over by name, as watch.sh passes over them.
SELF_WRITTEN = ("watch.pid", "checks.pid", "checks.observed", "master.observer")

# A session's facts block is computed again when an input moved, when its `next`
# instant passed, or when this many seconds passed since the last computation;
# otherwise it is renewed in place.
FACTS_RECOMPUTE_MAX_S = 300
# How far ahead a renewal puts `expires`.
FACTS_RENEW_S = 60
# A registration nobody has drawn from for this long is dropped.
SEEN_MAX_S = 600
# Passes further apart than this mean that the observer did not run in between,
# as while the machine slept. A session then had no fresh block to draw from and
# could not leave its mark, so that time is not counted.
PASS_GAP_S = 30
# What a session's inputs are compared by. Each run's own files are listed from
# these directories, and a file up to `SMALL_FILE` bytes is compared by content.
SESSION_DIRS = ("", "apply", "clause-exec", "halt", "halt/shift")
SMALL_FILE = 4096
# Rewritten on a clock of their own and read by neither display script.
SESSION_SKIP = ("watch.mode", "watch.next", "watch.failover-clock", "watch.state",
                "host-load.jsonl", "checks.snapshot", "feed.heartbeat", "feed.cursor",
                "feed.state")
# The pid files of the watcher and the poller, signed by content and by whether
# the process lives.
LOOP_PIDS = ("watch.pid", "checks.pid")
# The ages at which the shared predicates in liveness.sh and the status line stop
# reading a refreshed input as fresh, and the wait after a limit reset.
HEARTBEAT_STALE_S = 120
RELAY_SILENCE_S = 300
RELAY_AFTER_WAKE_S = 120
RESET_GRACE_S = 60

# The input keys each registered kind is computed with. The status line reads
# `session_id` and `transcript_path` from stdin and these from its environment.
SL_KEYS = ("CLAUDE_CONFIG_DIR", "XDG_STATE_HOME", "HOME", "CC_CMDS_AUTOPILOT_TZ",
           "CC_SL_SCREEN", "CC_SL_PANE_FIELDS", "CC_SL_TRACE")
PANE_KEYS = ("CC_CMDS_AUTOPILOT_TZ", "XDG_STATE_HOME", "HOME", "CLAUDE_CONFIG_DIR")
KINDS = {
    "sl": {"script": "statusline.sh", "head": "cc-sl-facts 1", "var": "CC_SL_FACTS_OUT",
           "keys": SL_KEYS, "extra": "transcript"},
    "pane": {"script": "run-pane.sh", "head": "cc-pane-facts 1", "var": "CC_PANE_FACTS_OUT",
             "keys": PANE_KEYS, "extra": "index"},
}
CHILD_PATH = "/usr/bin:/bin:/usr/sbin:/sbin"


# ---------------------------------------------------------------------------
# Paths and small readers
# ---------------------------------------------------------------------------

def state_home():
    return os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")


def state_root():
    return os.path.join(state_home(), "cc-cmds")


def run_root():
    return os.path.join(state_root(), "run")


def session_dir():
    return os.path.join(state_root(), "session")


def obs_dir():
    return os.path.join(state_root(), "observer")


def obs_path(*parts):
    return os.path.join(obs_dir(), *parts)


def env_float(name, default):
    try:
        v = float(os.environ.get(name, ""))
        if v > 0:
            return v
    except ValueError:
        pass
    return default


def hung_after():
    return env_float("CC_OBSERVER_HUNG_AFTER", DEFAULT_HUNG_AFTER)


def plugin_version(code_dir=HERE):
    path = os.path.join(os.path.dirname(code_dir), ".claude-plugin", "plugin.json")
    try:
        with open(path, "r", encoding="utf-8") as f:
            return str(json.load(f).get("version", "0.0.0"))
    except (OSError, ValueError, AttributeError):
        return "0.0.0"


def semver(v):
    core = str(v or "").split("-", 1)[0].split("+", 1)[0]
    out = []
    for part in core.split(".")[:3]:
        try:
            out.append(int(part))
        except ValueError:
            out.append(0)
    while len(out) < 3:
        out.append(0)
    return tuple(out)


def fingerprint(pid):
    """`LC_ALL=C ps -o lstart= -p <pid>`, whitespace normalised as liveness.sh does."""
    env = dict(os.environ)
    env["LC_ALL"] = "C"
    try:
        r = subprocess.run(["ps", "-o", "lstart=", "-p", str(int(pid))], env=env,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           stdin=subprocess.DEVNULL, timeout=5)
    except (OSError, ValueError, subprocess.SubprocessError):
        return ""
    return " ".join(r.stdout.decode("utf-8", "replace").split())


def pid_alive(pid):
    try:
        os.kill(int(pid), 0)
    except (OSError, ValueError, OverflowError, TypeError):
        return False
    return True


def same_process(pid, fp):
    return bool(fp) and pid_alive(pid) and fingerprint(pid) == fp


def read_text(path, limit=65536):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read(limit)
    except OSError:
        return None


def read_int(path):
    t = read_text(path, 256)
    if t is None:
        return None
    t = "".join(t.split())
    return int(t) if t.isdigit() else None


def write_atomic(path, data, mode=0o600):
    if isinstance(data, str):
        data = data.encode("utf-8")
    d = os.path.dirname(path)
    tmp = os.path.join(d, ".%s.tmp.%d.%s" % (os.path.basename(path), os.getpid(), secrets.token_hex(3)))
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    try:
        try:
            view = memoryview(data)
            while view:
                n = os.write(fd, view)
                view = view[n:]
        finally:
            os.close(fd)
        os.chmod(tmp, mode)
        os.rename(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def unlink_quiet(path):
    try:
        os.unlink(path)
    except OSError:
        pass


def touch(path):
    """Refresh the mtime, creating the file (0600) when it is missing."""
    try:
        os.utime(path, None)
    except FileNotFoundError:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT, 0o600)
        os.close(fd)
    except OSError:
        pass


def beat():
    """Refresh `heartbeat`: its mtime for this file's own readers, and the same
    epoch as its one line, so that a status line can age it with the `read`
    builtin instead of a `stat` process."""
    try:
        write_atomic(obs_path("heartbeat"), "%d\n" % int(time.time()))
    except OSError:
        pass


def make_dir(path, mode=0o700):
    os.makedirs(path, mode, exist_ok=True)
    os.chmod(path, mode)


def mtime_of(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return None


def read_record():
    try:
        with open(obs_path("record.json"), "r", encoding="utf-8") as f:
            rec = json.load(f)
    except (OSError, ValueError):
        return None
    if not isinstance(rec, dict) or rec.get("schema") != SCHEMA:
        return None
    try:
        rec["pid"] = int(rec["pid"])
    except (KeyError, TypeError, ValueError):
        return None
    return rec


def heartbeat_age(now=None):
    now = time.time() if now is None else now
    t = mtime_of(obs_path("heartbeat"))
    if t is None:
        t = mtime_of(obs_path("record.json"))
    return float("inf") if t is None else now - t


def judge(rec):
    """`ours` (with the observer's version), `hung`, or `none`.

    `hung` is a recorded process that is still the recorded process but whose
    heartbeat is older than `CC_OBSERVER_HUNG_AFTER` — a stopped or wedged
    observer, which `ensure` replaces as it replaces a missing one.
    """
    if rec is None or not same_process(rec["pid"], rec.get("fingerprint", "")):
        return "none", None
    if heartbeat_age() > hung_after():
        return "hung", None
    return "ours", str(rec.get("version", "0.0.0"))


# ---------------------------------------------------------------------------
# Switches and the trust boundary
# ---------------------------------------------------------------------------

def switched_off():
    return os.environ.get("CC_CMDS_OBSERVER", "") == "off" or bool(os.environ.get("CI"))


def in_stage():
    return bool(os.environ.get("CC_PIPELINE_SEGMENT") or os.environ.get("CC_PIPELINE_STAGE_ID"))


def sid_ok(sid):
    return bool(sid) and bool(SID_RE.match(sid)) and sid.strip(".") != ""


def run_dir_ok(rd):
    """A directory directly under the run root, not a link, at its own physical
    place, whose `plugin/cc-cmds` resolves inside it — `pin_hop_target`'s rule."""
    if not rd or not os.path.isabs(rd):
        return False
    rd = rd.rstrip("/")
    name = os.path.basename(rd)
    if name in ("", ".", ".."):
        return False
    rr = os.path.realpath(run_root())
    if os.path.realpath(os.path.dirname(rd)) != rr:
        return False
    if os.path.islink(rd) or not os.path.isdir(rd):
        return False
    rdp = os.path.realpath(rd)
    if rdp != os.path.join(rr, name):
        return False
    pp = os.path.realpath(os.path.join(rd, "plugin", "cc-cmds"))
    return pp.startswith(rdp + "/")


def protocol_ok(rd):
    t = read_text(os.path.join(rd, "plugin", "cc-cmds", "orchestrator", "observer-protocol"), 4096)
    return t is not None and t.split("\n", 1)[0] == PROTOCOL


# The directory of a run's copy under its run directory: `plugin` for the
# pinned first generation, `plugin.g<N>` for each later one.
COPY_DIR_RE = r"plugin(?:\.g(?:[2-9]|[1-9][0-9]+))?"


def script_ok(path, name):
    """`<name>` in this observer's own `orchestrator/`, or in one of a run's
    copies: the pinned `plugin/cc-cmds` or a later generation's
    `plugin.g<N>/cc-cmds` (N from 2, no leading zero)."""
    if not path or not os.path.isabs(path) or os.path.basename(path) != name:
        return False
    real = os.path.realpath(path)
    if os.path.basename(real) != name or not os.path.isfile(real):
        return False
    d = os.path.dirname(real)
    if d == os.path.realpath(HERE):
        return True
    rr = os.path.realpath(run_root())
    m = re.match(re.escape(rr) + r"/([^/]+)/" + COPY_DIR_RE + r"/cc-cmds/orchestrator$", d)
    return bool(m) and m.group(1) not in (".", "..")


def index_ok(path):
    if not path or not os.path.isabs(path):
        return False
    real = os.path.realpath(path)
    if os.path.dirname(real) != os.path.realpath(session_dir()):
        return False
    try:
        return stat.S_ISREG(os.stat(real).st_mode)
    except OSError:
        return False


def load_modules():
    """Every `observer_<job>.py` in this observer's own `orchestrator/`, by path."""
    mods = {}
    try:
        names = sorted(os.listdir(HERE))
    except OSError:
        return mods
    for name in names:
        m = MODULE_RE.match(name)
        if not m:
            continue
        path = os.path.join(HERE, name)
        if not os.path.isfile(path):
            continue
        try:
            spec = importlib.util.spec_from_file_location("cc_observer_" + m.group(1), path)
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
        except Exception as e:  # noqa: BLE001 — a broken module is skipped, not fatal
            log("모듈 적재 실패 %s: %s" % (name, e))
            continue
        job = getattr(mod, "JOB", None)
        pidf = getattr(mod, "PID_FILE", None)
        if job != m.group(1) or not isinstance(pidf, str) or not pidf or "/" in pidf:
            continue
        if not callable(getattr(mod, "probes", None)) or not callable(getattr(mod, "tick", None)):
            continue
        mods[job] = mod
    return mods


def job_refusal(mod, rd):
    """Why the job module cannot take this run, or None."""
    fn = getattr(mod, "accepts", None)
    if not callable(fn):
        return None
    try:
        return fn(rd)
    except Exception as e:  # noqa: BLE001 — a module that cannot answer refuses
        return "작업이 답하지 못했다: %s" % e


def child_env(extra=None):
    env = {k: v for k, v in os.environ.items() if not k.startswith("CC_PIPELINE_")}
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    if extra:
        env.update(extra)
    return env


def log(msg):
    try:
        sys.stdout.write("%s %s\n" % (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), msg))
        sys.stdout.flush()
    except (OSError, ValueError):
        pass


# ---------------------------------------------------------------------------
# Lock, stop, spawn — dashboard.py's shapes
# ---------------------------------------------------------------------------

def take_lock():
    """mkdir the lock; reclaim it from a dead holder by renaming it aside."""
    d = obs_path("lock")
    for attempt in (0, 1):
        try:
            os.mkdir(d, 0o700)
        except FileExistsError:
            if attempt or not lock_holder_dead(d):
                return False
            aside = "%s.stale.%d.%s" % (d, os.getpid(), secrets.token_hex(4))
            try:
                os.rename(d, aside)
            except OSError:
                return False
            shutil.rmtree(aside, ignore_errors=True)
            continue
        except OSError:
            return False
        try:
            tmp = os.path.join(d, ".holder.tmp")
            with open(tmp, "w", encoding="utf-8") as f:
                f.write("%d\n%s\n" % (os.getpid(), fingerprint(os.getpid())))
            os.rename(tmp, os.path.join(d, "holder"))
        except OSError:
            shutil.rmtree(d, ignore_errors=True)
            return False
        return True
    return False


def lock_holder_dead(d):
    try:
        with open(os.path.join(d, "holder"), "r", encoding="utf-8") as f:
            lines = f.read().split("\n")
    except OSError:
        try:
            return time.time() - os.stat(d).st_mtime > LOCK_ORPHAN_S
        except OSError:
            return False
    try:
        pid = int(lines[0])
    except (ValueError, IndexError):
        return True
    fp = lines[1] if len(lines) > 1 else ""
    return not same_process(pid, fp)


def release_lock():
    shutil.rmtree(obs_path("lock"), ignore_errors=True)


def stop_process(pid, fp):
    """SIGTERM a confirmed process, wait up to 5 s, then SIGKILL. True when it is gone."""
    if not same_process(pid, fp):
        return True
    try:
        os.kill(pid, signal.SIGTERM)
    except OSError:
        return not pid_alive(pid)
    deadline = time.monotonic() + STOP_WAIT_S
    while time.monotonic() < deadline:
        if not same_process(pid, fp):
            return True
        time.sleep(0.05)
    if same_process(pid, fp):
        try:
            os.kill(pid, signal.SIGKILL)
        except OSError:
            pass
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline:
            if not same_process(pid, fp):
                return True
            time.sleep(0.05)
    return not same_process(pid, fp)


def spawn(last_beat=None):
    """Double fork and setsid, as dashboard.py's `spawn`. Returns the grandchild pid."""
    argv = [sys.executable, os.path.abspath(__file__), "serve"]
    if last_beat is not None:
        argv.append("%d" % last_beat)
    logf = obs_path("observer.log")
    r, w = os.pipe()
    pid = os.fork()
    if pid == 0:
        try:
            os.close(r)
            try:
                os.setsid()
            except OSError:
                pass
            gpid = os.fork()
            if gpid == 0:
                os.close(w)
                try:
                    os.setsid()
                except OSError:
                    pass
                os.chdir("/")
                fd_in = os.open("/dev/null", os.O_RDONLY)
                fd_log = os.open(logf, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
                os.dup2(fd_in, 0)
                os.dup2(fd_log, 1)
                os.dup2(fd_log, 2)
                # Nothing the caller held open may outlive it in the observer: a
                # status line's harness reads its pipe to the end.
                os.closerange(3, 65536)
                env = child_env()
                # The system directories go after the caller's PATH, not before:
                # a job module runs `gh` by name, and on a host whose `gh` lives in
                # /usr/bin a leading /usr/bin would shadow the one the caller picked.
                env["PATH"] = (env["PATH"] + ":" if env.get("PATH") else "") + "/usr/bin:/bin"
                os.execve(sys.executable, argv, env)
            os.write(w, b"%d\n" % gpid)
        except BaseException:
            pass
        finally:
            os._exit(0)
    os.close(w)
    data = b""
    while True:
        chunk = os.read(r, 64)
        if not chunk:
            break
        data += chunk
    os.close(r)
    try:
        os.waitpid(pid, 0)
    except OSError:
        pass
    try:
        return int(data.strip())
    except ValueError:
        return None


# ---------------------------------------------------------------------------
# ensure / status / stop
# ---------------------------------------------------------------------------

def parse_ensure(argv):
    opts = {}
    names = ("--sl-session", "--sl-script", "--sl-transcript",
             "--pane-session", "--pane-script", "--pane-index")
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in names and i + 1 < len(argv):
            opts[a[2:].replace("-", "_")] = argv[i + 1]
            i += 2
        else:
            return None
    return opts


def register(opts):
    """Write the session registrations `ensure` was handed, after checking them."""
    for kind, prefix in (("sl", "sl_"), ("pane", "pane_")):
        sid = opts.get(prefix + "session", "")
        if not sid:
            continue
        k = KINDS[kind]
        if kind == "sl" and os.environ.get("CC_SL_PANE_FIELDS", ""):
            continue
        script = opts.get(prefix + "script", "")
        extra = opts.get(prefix + k["extra"], "")
        if not sid_ok(sid) or not script_ok(script, k["script"]):
            continue
        if kind == "pane" and not index_ok(extra):
            continue
        try:
            cwd = os.getcwd()
        except OSError:
            cwd = "/"
        pairs = [("script", script), ("sid", sid), (k["extra"], extra), ("cwd", cwd)]
        for name in k["keys"]:
            if name in os.environ:
                pairs.append(("env." + name, os.environ[name]))
        if any("\n" in v or "\r" in v for _, v in pairs):
            continue
        d = obs_path(kind)
        make_dir(d)
        # The mark goes first, so a session registered again after its old one
        # was dropped is never seen with the old age.
        write_atomic(os.path.join(d, sid + ".seen"), "1")
        write_atomic(os.path.join(d, sid + ".reg"), "".join("%s=%s\n" % kv for kv in pairs))


def write_record(gpid, mine):
    write_atomic(obs_path("record.json"), json.dumps({
        "schema": SCHEMA, "pid": gpid, "fingerprint": fingerprint(gpid),
        "version": mine, "root": os.path.realpath(CODE_ROOT),
        "started": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }, sort_keys=True) + "\n")
    write_atomic(obs_path("observer.pid"), "%d\n" % gpid)
    beat()


def ensure_daemon():
    mine = plugin_version()
    # Read before anything is judged or stopped: the observer being replaced may
    # beat once more, and `write_record` beats for the new one.
    last_beat = mtime_of(obs_path("heartbeat"))
    verdict, theirs = judge(read_record())
    if verdict == "ours" and semver(mine) <= semver(theirs):
        return 0
    if not take_lock():
        return 0
    try:
        rec = read_record()
        verdict, theirs = judge(rec)
        if verdict == "ours" and semver(mine) <= semver(theirs):
            return 0
        if verdict in ("ours", "hung"):
            if not stop_process(rec["pid"], rec.get("fingerprint", "")):
                return 0
        gpid = spawn(last_beat)
        if gpid is None:
            return 0
        try:
            write_record(gpid, mine)
        except OSError:
            try:
                os.kill(gpid, signal.SIGTERM)
            except OSError:
                pass
        return 0
    finally:
        release_lock()


def ensure(opts):
    """Steps in order: switch, stage, state directory, registration, judge, start.

    `ensure.at` is not written here: the shell that started this process took
    its turn, and stamped that file, before starting it (`observer-turn.sh`).
    """
    if switched_off() or in_stage():
        return 0
    try:
        make_dir(obs_dir())
    except OSError:
        return 0
    try:
        if opts:
            register(opts)
    except Exception:  # noqa: BLE001 — ensure never fails
        pass
    try:
        return ensure_daemon()
    except Exception:  # noqa: BLE001
        return 0


def status():
    if switched_off():
        print("off")
        return 0
    rec = read_record()
    if rec is None or not same_process(rec["pid"], rec.get("fingerprint", "")):
        print("absent")
    elif heartbeat_age() > hung_after():
        print("hung")
    else:
        print("running")
    return 0


def stop():
    rec = read_record()
    got = False
    deadline = time.monotonic() + 2.0
    while not got and time.monotonic() < deadline and os.path.isdir(obs_dir()):
        got = take_lock()
        if not got:
            time.sleep(0.1)
    try:
        if rec is not None:
            stop_process(rec["pid"], rec.get("fingerprint", ""))
        unlink_quiet(obs_path("record.json"))
        unlink_quiet(obs_path("observer.pid"))
    finally:
        if got:
            release_lock()
    return 0


# ---------------------------------------------------------------------------
# adopt (the caller's side)
# ---------------------------------------------------------------------------

def adopt(argv):
    rd = job = None
    args = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--run-dir" and i + 1 < len(argv):
            rd = argv[i + 1]
            i += 2
        elif a == "--job" and i + 1 < len(argv):
            job = argv[i + 1]
            i += 2
        elif a == "--":
            args = argv[i + 1:]
            break
        else:
            sys.stderr.write("observer adopt: 알 수 없는 인자 %s\n" % a)
            return 2
    if switched_off():
        sys.stderr.write("observer adopt: 끄기 스위치\n")
        return 1
    if in_stage():
        sys.stderr.write("observer adopt: 스테이지 환경\n")
        return 1
    if not rd or not job or not JOB_RE.match(job):
        sys.stderr.write("observer adopt: --run-dir 와 --job 이 필요하다\n")
        return 2
    mods = load_modules()
    if job not in mods:
        sys.stderr.write("observer adopt: 모르는 작업 %s\n" % job)
        return 2
    rd = rd.rstrip("/")
    if not run_dir_ok(rd):
        sys.stderr.write("observer adopt: 런 루트 밖이거나 심볼릭 링크인 런 디렉터리\n")
        return 2
    if not protocol_ok(rd):
        sys.stderr.write("observer adopt: 규약 표지가 없거나 모르는 판본\n")
        return 2
    why = job_refusal(mods[job], rd)
    if why is not None:
        sys.stderr.write("observer adopt: 거절 — %s\n" % why)
        return 2
    if any("\n" in a for a in args):
        sys.stderr.write("observer adopt: 개행이 든 인자\n")
        return 2
    jd = os.path.join(rd, "observer.jobs")
    argsf = os.path.join(jd, job + ".args")
    try:
        make_dir(jd)
        write_atomic(argsf, "".join(a + "\n" for a in args))
    except OSError as e:
        sys.stderr.write("observer adopt: 인자 기록 실패 %s\n" % e)
        return 1
    ensure({})
    ad = obs_path("adopt.d")
    req = os.path.join(ad, "%s.%s" % (os.path.basename(rd), job))
    try:
        make_dir(ad)
        unlink_quiet(req + ".no")
        write_atomic(req, rd + "\n")
    except OSError as e:
        unlink_quiet(argsf)
        sys.stderr.write("observer adopt: 요청 기록 실패 %s\n" % e)
        return 1
    pidf = os.path.join(rd, mods[job].PID_FILE)
    deadline = time.monotonic() + ADOPT_WAIT_S
    while True:
        dpid = read_int(obs_path("observer.pid"))
        if dpid and read_int(pidf) == dpid and pid_alive(dpid):
            return 0
        if os.path.exists(req + ".no"):
            reason = (read_text(req + ".no", 4096) or "").strip()
            unlink_quiet(req + ".no")
            sys.stderr.write("observer adopt: 거절 — %s\n" % (reason or "사유 없음"))
            return 1
        if time.monotonic() >= deadline:
            break
        time.sleep(ADOPT_POLL_S)
    # Given up: the caller now runs its own loop, so nothing may make the
    # observer claim this job behind it.
    unlink_quiet(req)
    unlink_quiet(argsf)
    sys.stderr.write("observer adopt: 시한 안에 채택되지 않았다\n")
    return 1


# ---------------------------------------------------------------------------
# The observer
# ---------------------------------------------------------------------------

class Job:
    def __init__(self, args):
        self.args = list(args)
        self.deadline = None
        self.pending = True
        self.thread = None
        # The first pass this job was due on and found no slot, and the last
        # `바퀴 미룸` line it left; both None while it is not waiting.
        self.waiting_since = None
        self.wait_logged = None


class Run:
    def __init__(self, rd):
        self.rd = rd
        self.jobs = {}
        self.sig = None


class Ctx:
    """What a job module is handed. Bound to one job."""

    def __init__(self, daemon, job):
        self._d = daemon
        self.job = job
        self.pid = daemon.pid

    def call_limit(self):
        """This job's limit on one call: the module's `CALL_TIMEOUT_S`, at most
        `CHILD_TIMEOUT_MAX_S`, or `CHILD_TIMEOUT_S` when the module sets none."""
        mod = self._d.mods.get(self.job)
        own = getattr(mod, "CALL_TIMEOUT_S", None)
        try:
            own = float(own) if own is not None and not isinstance(own, bool) else None
        except (TypeError, ValueError):
            own = None
        if own is None or own <= 0:
            return CHILD_TIMEOUT_S
        return min(own, CHILD_TIMEOUT_MAX_S)

    def call(self, run, argv, timeout=None):
        """Run one of the run's pinned scripts: (rc, stdout)."""
        if not argv or not SCRIPT_RE.match(str(argv[0])) or not run_dir_ok(run):
            return 127, ""
        path = os.path.join(run, "plugin", "cc-cmds", "orchestrator", argv[0])
        if not os.path.isfile(path):
            return 127, ""
        cap = self.call_limit()
        try:
            t = cap if timeout is None else min(float(timeout), cap)
        except (TypeError, ValueError):
            t = cap
        env = child_env({"CC_OBSERVER_PID": str(self._d.pid)})
        try:
            p = subprocess.Popen(["bash", path] + [str(a) for a in argv[1:]], env=env, cwd="/",
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, start_new_session=True)
        except OSError:
            return 127, ""
        self._d.track(p)
        try:
            out, _ = p.communicate(timeout=t)
        except subprocess.TimeoutExpired:
            kill_group(p)
            try:
                p.communicate(timeout=2)
            except subprocess.SubprocessError:
                pass
            return -signal.SIGKILL, ""
        finally:
            self._d.untrack(p)
        return p.returncode, out.decode("utf-8", "replace")

    def drop(self, run):
        self._d.request_drop(run, self.job)

    def args(self, run):
        r = self._d.runs.get(run)
        j = r.jobs.get(self.job) if r else None
        return list(j.args) if j else []

    def log(self, msg):
        log("[%s] %s" % (self.job, msg))

    def slots(self):
        """(slots held now, `CHILD_LIMIT`); the count is None when the run table
        kept changing under this thread's read."""
        for _ in range(3):
            try:
                return self._d.busy(), CHILD_LIMIT
            except RuntimeError:
                continue
        return None, CHILD_LIMIT

    def signature_excluding(self, run, names):
        """The observer's own signature of `run`, by its probe set and file
        signatures, without the probes named in `names` (`LEDGER` for the
        ledger, a path relative to the run directory otherwise). None when the
        run is not adopted."""
        r = self._d.runs.get(run)
        if r is None:
            return None
        for _ in range(3):
            try:
                return self._d.signature(r, exclude=tuple(names))
            except RuntimeError:
                continue
        return None

    def ledger_path(self, run):
        """The ledger `ledger-path` names, when it is an absolute path."""
        led = (read_text(os.path.join(run, "ledger-path"), 4096) or "").split("\n", 1)[0]
        return led if led and os.path.isabs(led) else None


def kill_group(p):
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except OSError:
        try:
            p.kill()
        except OSError:
            pass


class Daemon:
    def __init__(self, last_beat=None):
        self.pid = os.getpid()
        # The last pass that aged the registrations, at first the heartbeat of
        # the observer before this one; and the instant their age counts from
        # when they were last drawn before it.
        self.aged_at = last_beat
        self.age_from = float("-inf")
        self.started = time.monotonic()
        self.period = env_float("CC_OBSERVER_PERIOD", DEFAULT_PERIOD)
        self.grace = env_float("CC_OBSERVER_GRACE", DEFAULT_GRACE)
        self.tick_defer_log = env_float("CC_OBSERVER_TICK_DEFER_LOG", TICK_DEFER_LOG_S)
        self.exit_reason = None   # "대체" or "유예" once `serve` decides to end
        self.signum = None        # the last end signal received
        self.mods = load_modules()
        self.runs = {}
        self.facts = {}        # (kind, sid) -> {"sig", "retry", "at"}
        self.facts_started = {}  # (kind, sid) -> pass time its last recomputation started
        self.children = []     # recompute children
        self.read_cache = {}   # (what, path) -> (stat key, value read from the file)
        self.read_used = set()  # the keys of `read_cache` this pass asked for
        self.pass_memo = {}    # what one pass works out once for every session
        self.batches = {}      # job -> thread
        self.batch_wait = {}   # job -> {"since", "logged"} while deferred
        self.drops = []
        self.live = set()
        self.mu = threading.Lock()
        self.stopping = False
        self.idle_since = time.monotonic()
        self.inuse = None
        skip = set(SELF_WRITTEN)
        for m in self.mods.values():
            skip.add(m.PID_FILE)
        self.skip = skip

    # -- bookkeeping -------------------------------------------------------

    def track(self, p):
        with self.mu:
            self.live.add(p)

    def untrack(self, p):
        with self.mu:
            self.live.discard(p)

    def request_drop(self, rd, job):
        with self.mu:
            self.drops.append((rd, job))

    def busy(self):
        n = len(self.children)
        for run in self.runs.values():
            for j in run.jobs.values():
                if j.thread is not None and j.thread.is_alive():
                    n += 1
        for t in self.batches.values():
            if t.is_alive():
                n += 1
        return n

    # A BATCH JOB THAT IS NOT RUNNING KEEPS ONE SLOT FOR ITSELF. Every pass
    # starts the ticks and the fact recomputations before it calls `batch`, and
    # under a heavy host a tick holds its slot up to the child timeout, so with a
    # shared limit the ticks of the previous pass were still alive whenever
    # `batch` looked, and the batched question ran only on the first pass of a
    # fresh observer. The ticks and the recomputations therefore stop one slot
    # short of the limit for every batch job that has runs and is not running,
    # and the limit on all of them together stays `CHILD_LIMIT`.
    def batch_reserve(self):
        n = 0
        for job, mod in self.mods.items():
            if not callable(getattr(mod, "batch", None)):
                continue
            t = self.batches.get(job)
            if t is not None and t.is_alive():
                continue
            if any(job in r.jobs for r in self.runs.values()):
                n += 1
        return n

    def tick_room(self):
        return self.busy() < CHILD_LIMIT - self.batch_reserve()

    # A TICK THAT IS DUE COMES BEFORE A FACT RECOMPUTATION, AND THE LONGEST
    # WAITING TICK FIRST. A pass starts the ticks, then reaps the finished
    # recomputations and starts new ones, so a slot a reaped recomputation freed
    # went straight back to the recomputations; with dozens of registrations
    # running up to the child timeout on a loaded host, the ticks saw a free slot
    # almost never, and when they did the run that came first in the table took
    # it. So `start_ticks` collects every run's due jobs and starts them by the
    # time each first found no slot, and while any due job is left waiting the
    # same pass starts a recomputation only when none is running: one is kept
    # going so the status line never stops outright, even when that one goes a
    # slot over the limit for the child timeout. The batch reservation is
    # unchanged.
    def start_ticks(self, due, now):
        """Start the due jobs, longest waiting first; the number left waiting."""
        due.sort(key=lambda c: c[2].waiting_since if c[2].waiting_since is not None else now)
        waiting = 0
        for rd, job, j in due:
            if self.tick_room():
                j.waiting_since = None
                j.wait_logged = None
                was = j.pending
                j.pending = False
                j.thread = threading.Thread(target=self.run_tick, args=(rd, job, j, was, now), daemon=True)
                j.thread.start()
                continue
            waiting += 1
            if j.waiting_since is None:
                j.waiting_since = j.wait_logged = now
            elif now - j.wait_logged >= self.tick_defer_log:
                j.wait_logged = now
                log("바퀴 미룸 %s %s — 슬롯 %d/%d 가 %d초째 차 있다"
                    % (job, rd, self.busy(), CHILD_LIMIT, int(now - j.waiting_since)))
        return waiting

    # A deferred batch leaves a line once a starved stretch reaches
    # `BATCH_DEFER_LOG_S`, and again after each further stretch of that length,
    # so a job that stops being asked about is visible in `observer.log`.
    def batch_deferred(self, job, now):
        w = self.batch_wait.setdefault(job, {"since": now, "logged": now})
        if now - w["logged"] >= BATCH_DEFER_LOG_S:
            w["logged"] = now
            log("batch 미룸 %s — 슬롯 %d/%d 가 %d초째 차 있다"
                % (job, self.busy(), CHILD_LIMIT, int(now - w["since"])))

    # -- start and end -----------------------------------------------------

    def start(self):
        make_dir(obs_dir())
        beat()
        self.write_inuse()
        self.restore()
        names = sorted(k for k in os.environ if k.startswith("CC_OBSERVER_"))
        log("관측기 기동 pid=%d 판본=%s 모듈=%s 부모=%s 환경=%s"
            % (self.pid, plugin_version(), ",".join(sorted(self.mods)), parent_note(),
               ",".join(names) or "-"))

    def write_inuse(self):
        cr = os.path.realpath(CODE_ROOT)
        rr = os.path.realpath(run_root())
        m = re.match(re.escape(rr) + r"/([^/]+)/" + COPY_DIR_RE + r"/cc-cmds$", cr)
        if not m or m.group(1) in (".", ".."):
            return
        path = os.path.join(rr, m.group(1), "observer.code-inuse")
        try:
            write_atomic(path, "pid=%d\nfingerprint=%s\n" % (self.pid, fingerprint(self.pid)))
            self.inuse = path
        except OSError:
            self.inuse = None

    def shutdown(self):
        with self.mu:
            live = list(self.live)
        for p in live:
            kill_group(p)
        for c in self.children:
            kill_group(c["p"])
            unlink_quiet(c["out"])
            if c["rows"]:
                unlink_quiet(c["rows"])
        for run in self.runs.values():
            for job in run.jobs:
                pidf = os.path.join(run.rd, self.mods[job].PID_FILE)
                if read_int(pidf) == self.pid:
                    unlink_quiet(pidf)
        rec = read_record()
        if rec is not None and rec["pid"] == self.pid:
            unlink_quiet(obs_path("record.json"))
        if read_int(obs_path("observer.pid")) == self.pid:
            unlink_quiet(obs_path("observer.pid"))
        if self.inuse:
            t = read_text(self.inuse, 4096) or ""
            if ("pid=%d\n" % self.pid) in t:
                unlink_quiet(self.inuse)
        if self.exit_reason:
            why = self.exit_reason
        elif self.signum is not None:
            why = "신호 %d" % self.signum
        else:
            why = "그 밖"
        log("관측기 종료 pid=%d 사유=%s" % (self.pid, why))

    def restore(self):
        """Re-adopt from the session indexes: runs with `.args`, the mark and no `done`."""
        try:
            names = sorted(os.listdir(session_dir()))
        except OSError:
            return
        rids = []
        for name in names:
            p = os.path.join(session_dir(), name)
            try:
                if not stat.S_ISREG(os.lstat(p).st_mode):
                    continue
            except OSError:
                continue
            for line in (read_text(p) or "").split("\n"):
                line = line.strip()
                if RID_RE.match(line) and line not in rids:
                    rids.append(line)
        for rid in rids:
            rd = os.path.join(run_root(), rid)
            if not run_dir_ok(rd) or not protocol_ok(rd) or os.path.exists(os.path.join(rd, "done")):
                continue
            try:
                files = sorted(os.listdir(os.path.join(rd, "observer.jobs")))
            except OSError:
                continue
            for f in files:
                if not f.endswith(".args"):
                    continue
                job = f[:-5]
                if job not in self.mods:
                    continue
                text = read_text(os.path.join(rd, "observer.jobs", f))
                if text is None:
                    continue
                args = text.split("\n")
                if args and args[-1] == "":
                    args.pop()
                self.adopt_run(rd, job, args, "복원")

    # -- adoption ----------------------------------------------------------

    def adopt_run(self, rd, job, args, why):
        try:
            make_dir(os.path.join(rd, "observer.wake.d"))
            write_atomic(os.path.join(rd, self.mods[job].PID_FILE), "%d" % self.pid)
        except OSError as e:
            log("채택 실패 %s %s: %s" % (rd, job, e))
            return False
        run = self.runs.get(rd)
        if run is None:
            run = self.runs[rd] = Run(rd)
        j = run.jobs.get(job)
        if j is None:
            run.jobs[job] = Job(args)
        else:
            j.args = list(args)
            j.pending = True
        log("채택(%s) %s %s" % (why, rd, job))
        return True

    def take_requests(self):
        ad = obs_path("adopt.d")
        try:
            names = sorted(os.listdir(ad))
        except OSError:
            return
        for name in names:
            if name.startswith(".") or name.endswith(".no"):
                continue
            path = os.path.join(ad, name)
            rid, _, job = name.rpartition(".")
            rd = (read_text(path, 4096) or "").split("\n", 1)[0].rstrip("/")
            unlink_quiet(path)
            reason = self.refusal(rd, rid, job)
            if reason is None:
                text = read_text(os.path.join(rd, "observer.jobs", job + ".args"))
                if text is None:
                    reason = "인자 파일이 없다"
                else:
                    args = text.split("\n")
                    if args and args[-1] == "":
                        args.pop()
                    if not self.adopt_run(rd, job, args, "요청"):
                        reason = "pid 파일을 쓰지 못했다"
            if reason is not None:
                try:
                    write_atomic(path + ".no", reason + "\n")
                except OSError:
                    pass

    def refusal(self, rd, rid, job):
        if not JOB_RE.match(job or "") or job not in self.mods:
            return "모르는 작업"
        if not run_dir_ok(rd) or os.path.basename(rd) != rid:
            return "런 디렉터리가 신뢰 경계 밖이다"
        if not protocol_ok(rd):
            return "규약 표지가 없거나 모르는 판본"
        return job_refusal(self.mods[job], rd)

    def apply_drops(self):
        with self.mu:
            drops, self.drops = self.drops, []
        for rd, job in drops:
            self.drop(rd, job)

    def drop(self, rd, job):
        run = self.runs.get(rd)
        if run is None or job not in run.jobs:
            return
        del run.jobs[job]
        unlink_quiet(os.path.join(rd, "observer.jobs", job + ".args"))
        pidf = os.path.join(rd, self.mods[job].PID_FILE)
        if read_int(pidf) == self.pid:
            unlink_quiet(pidf)
        if not run.jobs:
            del self.runs[rd]
        log("내려놓음 %s %s" % (rd, job))

    # -- observing ---------------------------------------------------------

    def probes_of(self, run):
        globs = list(BASE_PROBES)
        for job in run.jobs:
            try:
                extra = self.mods[job].probes(run.rd)
            except Exception:  # noqa: BLE001
                extra = []
            for g in extra or []:
                if isinstance(g, str) and g and not g.startswith("/") and ".." not in g.split("/") \
                        and g not in globs:
                    globs.append(g)
        return globs

    def signature(self, run, exclude=()):
        rd = run.rd
        items = []
        seen = set()
        for g in self.probes_of(run):
            if g in exclude:
                continue
            if g == "LEDGER":
                led = (read_text(os.path.join(rd, "ledger-path"), 4096) or "").split("\n", 1)[0]
                if led and os.path.isabs(led):
                    items.append(("LEDGER", stat_sig(led)))
                continue
            if g.endswith("/"):
                items.append((g, dir_sig(os.path.join(rd, g))))
                continue
            for p in sorted(glob.glob(os.path.join(rd, g))):
                rel = os.path.relpath(p, rd)
                if rel in seen or rel in exclude or os.path.basename(p) in self.skip:
                    continue
                seen.add(rel)
                if rel == "relay.live":
                    items.append((rel, relay_sig(p)))
                    continue
                items.append((rel, stat_sig(p)))
                if p.endswith(".pid"):
                    items.append((rel, "alive", pid_alive(read_int(p))))
        return tuple(items)

    def observe(self, run, now):
        """Sign one run and mark its jobs pending on a change; the jobs whose tick
        is due and not running, as (run directory, job, Job)."""
        if not os.path.isdir(run.rd):
            for job in list(run.jobs):
                self.drop(run.rd, job)
            return []
        sig = self.signature(run)
        changed = run.sig is not None and sig != run.sig
        run.sig = sig
        self.reap_fifos(run)
        if changed:
            touch(os.path.join(run.rd, "observer.wake"))
            self.wake_fifos(run)
        due = []
        for job, j in list(run.jobs.items()):
            if changed:
                j.pending = True
            if not (j.pending or (j.deadline is not None and now >= j.deadline)):
                continue
            if j.thread is not None and j.thread.is_alive():
                continue
            due.append((run.rd, job, j))
        return due

    def run_tick(self, rd, job, j, changed, now):
        try:
            res = self.mods[job].tick(Ctx(self, job), rd, changed, now)
            j.deadline = float(res) if res is not None else None
        except Exception as e:  # noqa: BLE001
            log("tick 실패 %s %s: %s" % (rd, job, e))
            j.deadline = now + 60

    def batch(self, now):
        for job, mod in self.mods.items():
            fn = getattr(mod, "batch", None)
            if not callable(fn):
                continue
            runs = [rd for rd, r in self.runs.items() if job in r.jobs]
            if not runs:
                continue
            t = self.batches.get(job)
            if t is not None and t.is_alive():
                continue
            if self.busy() >= CHILD_LIMIT:
                self.batch_deferred(job, now)
                continue
            self.batch_wait.pop(job, None)

            def work(fn=fn, job=job, runs=runs):
                try:
                    fn(Ctx(self, job), runs, now)
                except Exception as e:  # noqa: BLE001
                    log("batch 실패 %s: %s" % (job, e))
            t = threading.Thread(target=work, daemon=True)
            self.batches[job] = t
            t.start()

    def reap_fifos(self, run):
        wd = os.path.join(run.rd, "observer.wake.d")
        try:
            names = os.listdir(wd)
        except OSError:
            return
        for name in names:
            if not name.endswith(".fifo"):
                continue
            owner = name[:-5].rpartition(".")[2]
            if owner.isdigit() and not pid_alive(int(owner)):
                unlink_quiet(os.path.join(wd, name))

    def wake_fifos(self, run):
        """One newline per FIFO, and only into one that holds none already."""
        wd = os.path.join(run.rd, "observer.wake.d")
        try:
            names = sorted(os.listdir(wd))
        except OSError:
            return
        for name in names:
            if not name.endswith(".fifo"):
                continue
            path = os.path.join(wd, name)
            try:
                if not stat.S_ISFIFO(os.lstat(path).st_mode):
                    continue
            except OSError:
                continue
            try:
                w = os.open(path, os.O_WRONLY | os.O_NONBLOCK)
            except OSError:
                # ENXIO: nobody is reading. Skipped this pass, never waited on.
                continue
            try:
                r = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
                try:
                    n = struct.unpack("i", fcntl.ioctl(r, termios.FIONREAD, b"\0\0\0\0"))[0]
                finally:
                    os.close(r)
                if n == 0:
                    os.write(w, b"\n")
            except OSError as e:
                if e.errno not in (errno.EAGAIN, errno.EPIPE):
                    log("깨움 실패 %s: %s" % (path, e))
            finally:
                os.close(w)

    # -- precomputed facts -------------------------------------------------
    #
    # A BLOCK IS RENEWED RATHER THAN COMPUTED AGAIN WHILE NOTHING IT WAS DRAWN
    # FROM MOVED. Every pass signs each registered session's inputs. The scripts
    # give a block the instant it can next change with no input changing (`next`),
    # so while the signature holds, that instant is ahead and the last
    # computation is less than `FACTS_RECOMPUTE_MAX_S` old, an expiring block only
    # has its clock lines rewritten, which costs no process.
    #
    # WHAT IS REFRESHED ALL THE TIME IS SIGNED BY ITS FRESHNESS, NOT ITS TIME. A
    # heartbeat, `relay.live`, a waiting marker and the watcher's note of when it
    # first saw a wake key are read apart, and what they say is signed with
    # whether each clock in them is still inside the age its readers accept.
    # Signed whole, a run at rest would be computed again at every refresh.
    # The CI wake times are not here: only the shared predicates work them out,
    # and the ceiling above brings such a change to the screen.

    def read_as(self, path, what, fn, st=None):
        """`fn(text)` of the file, read again only when its stat moved; None
        when the file cannot be read. The stat is taken before the read, so a
        write during the read is seen by the next pass."""
        try:
            st = st or os.stat(path)
        except OSError:
            return None
        mark = (st.st_mtime_ns, st.st_size, st.st_ino)
        key = (what, path)
        self.read_used.add(key)
        got = self.read_cache.get(key)
        if got is not None and got[0] == mark:
            return got[1]
        text = read_text(path, 1 << 26)
        if text is None:
            return None
        val = fn(text)
        self.read_cache[key] = (mark, val)
        return val

    def text_of(self, path, st=None):
        return self.read_as(path, "text", lambda t: t, st)

    def drop_unread(self):
        """Forget the cached files this pass did not ask for."""
        for key in [k for k in self.read_cache if k not in self.read_used]:
            del self.read_cache[key]

    def stall_limit(self, rd, code):
        """The stall threshold `cc_effective_stall` would give: the value in
        `watch.stall` while its writer lives, else the one default declared in
        the `watch.sh` beside the display script, else None. The writer's start
        time is not compared."""
        ln = ((self.text_of(os.path.join(rd, "watch.stall")) or "") + "\n\n").split("\n")
        v = "".join(ln[0].split())
        if v.isdigit() and int(v) > 0 and line_alive(ln[1]):
            return int(v)
        decl = self.read_as(os.path.join(code, "watch.sh"), "stall", STALL_RE.findall) or []
        return int(decl[0]) if len(decl) == 1 and int(decl[0]) > 0 else None

    def busy_marks(self):
        """The fleet's run markers by run id, with whether each holder lives."""
        out = self.pass_memo.get("busy")
        if out is None:
            out = self.pass_memo["busy"] = {}
            d = os.path.join(state_root(), "pace", "busy")
            for name, st in list_files(d):
                t = self.text_of(os.path.join(d, name), st) or ""
                ln = (t + "\n\n\n").split("\n")
                out.setdefault("".join(ln[2].split()), []).append((name, t, line_alive(ln[0])))
        return out

    def worktree_head(self, wt):
        """The commit a worktree's HEAD names, read from its files: no `git` is
        run on a pass."""
        gd = os.path.join(wt, ".git")
        if not os.path.isdir(gd):
            t = self.text_of(gd) or ""
            if not t.startswith("gitdir:"):
                return None
            gd = os.path.join(wt, t[len("gitdir:"):].strip())
        head = (self.text_of(os.path.join(gd, "HEAD")) or "").strip()
        if not head.startswith("ref:"):
            return head
        ref = head[len("ref:"):].strip()
        common = os.path.join(gd, (self.text_of(os.path.join(gd, "commondir")) or ".").strip())
        t = self.text_of(os.path.join(common, ref))
        if t is not None:
            return t.strip()

        def packed(text):
            for ln in text.split("\n"):
                sha, _, name = ln.partition(" ")
                if name == ref:
                    return sha
            return ""
        return self.read_as(os.path.join(common, "packed-refs"), "ref " + ref, packed)

    def relay_mark(self, rd, text, led, now):
        """`relay.live` without `refreshed=`, whether that refresh is fresh,
        whether the relay lives and whether each wake time it names is long
        past; then the files its waits are judged by."""
        val = {}
        for ln in text.split("\n"):
            k, sep, v = ln.partition("=")
            if sep:
                val[k] = v.strip()
        ref = val.get("refreshed", "")
        out = [without_line(text, "refreshed="), line_alive(text.split("\n", 1)[0]),
               ref.isdigit() and now - int(ref) < RELAY_SILENCE_S]
        resets = [e.rpartition(":") for e in val.get("reset", "").split(",") if ":" in e]
        for at, grace in [(ep, RESET_GRACE_S) for _, _, ep in resets] \
                + [(val.get("defer", ""), 0), (val.get("resume", ""), 0)]:
            out.append(at.isdigit() and now - int(at) - grace > RELAY_AFTER_WAKE_S)
        for key, _, _ in resets:
            # The stream of the attempt whose limit is waited out.
            ld = os.path.join(rd, "log")
            if key.startswith("교대#"):
                out.append(stat_sig(os.path.join(ld, "shift-%s.json" % key[len("교대#"):])))
            else:
                out.append(tuple((n, st.st_mtime_ns, st.st_size) for n, st in list_files(ld)
                                 if n.startswith(key + "#") and n.endswith(".json")))
        segs = [s for f in ("ci", "stages") for s in val.get(f, "").split(",") if s not in ("", "-")]
        if segs and led:
            trees = self.read_as(led, "worktrees", segment_worktrees) or {}
            for s in segs:
                if trees.get(s):
                    out.append((s, self.worktree_head(trees[s])))
        return tuple(out)

    def file_mark(self, rd, rel, st, led, code, now):
        """What one file of a run directory is compared by."""
        path = os.path.join(rd, rel)
        text = self.text_of(path, st) if st.st_size <= SMALL_FILE or rel in READ_APART \
            or rel.endswith(".waiting") else None
        if rel == "watch.heartbeat":
            grew = GROWTH_RE.findall(text or "")
            return (grew[-1] if grew else None, now - int(st.st_mtime) > HEARTBEAT_STALE_S)
        if rel == "relay.live":
            return self.relay_mark(rd, text or "", led, now)
        if rel == "watch.relay-seen":
            ats = [ln.rpartition("\t")[2] for ln in (text or "").split("\n")]
            return (text, tuple(a.isdigit() and now - int(a) > RELAY_AFTER_WAKE_S for a in ats))
        if rel.endswith(".waiting") and "/" not in rel:
            limit = self.stall_limit(rd, code)
            at = last_value(text or "", "갱신=")
            fresh = None
            if limit is not None:
                fresh = at.isdigit() and now - int(at) < limit
            return (without_line(text or "", "갱신="), line_alive(last_value(text or "", "보유자=")), fresh)
        out = [text if text is not None else (st.st_size, st.st_mtime_ns)]
        ln = ((text or "") + "\n\n\n").split("\n")
        if rel == "shift.live":
            out += [line_alive(ln[0]), line_alive(ln[2])]
        elif rel == "watch.stall":
            out.append(line_alive(ln[1]))
        elif rel.endswith((".pid", ".sup", ".sup.self")):
            out.append(line_alive(ln[0]))
        # The scripts read these files' own times, so a rewrite of the same
        # bytes moves what they show. The two loops' pid files are apart: a loop
        # writes its own again every cycle, and no script reads when.
        if rel not in LOOP_PIDS and (rel == "done" or rel.endswith((".pid", ".launch"))
                                     or ".pid.settling" in rel):
            out.append(int(st.st_mtime))
        return tuple(out)

    def run_sig(self, rid, code, now):
        """The part of a signature one run gives, worked out once a pass for
        every session and kind that shows it."""
        key = (rid, code)
        if key in self.pass_memo:
            return self.pass_memo[key]
        rd = os.path.join(run_root(), rid)
        led = (self.text_of(os.path.join(rd, "ledger-path")) or "").split("\n", 1)[0]
        items = []
        for sub in SESSION_DIRS:
            for name, st in list_files(os.path.join(rd, sub)):
                if name in SESSION_SKIP or name.endswith(".log"):
                    continue
                rel = os.path.join(sub, name)
                items.append((rel, self.file_mark(rd, rel, st, led, code, now)))
        if led:
            items.append(("ledger", stat_sig(led)))
            items.append(("plan", stat_sig(os.path.join(os.path.dirname(led), rid + ".plan.md"))))
        items.append(("busy", tuple(self.busy_marks().get(rid, ()))))
        out = self.pass_memo[key] = tuple(items)
        return out

    def session_sig(self, kind, sid, reg, now):
        """Everything a session's block is computed from, as one value."""
        idx = reg["index"] if kind == "pane" else os.path.join(session_dir(), sid)
        code = os.path.dirname(reg["script"])
        items = [("reg", tuple(sorted(reg.items()))), ("index", stat_sig(idx))]
        seen = set()
        for rid in (self.text_of(idx) or "").split("\n"):
            rid = rid.strip()
            if not rid or "/" in rid or rid in (".", "..") or rid in seen:
                continue
            seen.add(rid)
            items.append((rid, self.run_sig(rid, code, int(now))))
        items.append(("borrow", stat_sig(borrow_path(reg))))
        if kind == "pane":
            items.append(("title", stat_sig(os.path.join(state_root(), "session-title-now", sid))))
        return tuple(items)

    def registrations(self, now):
        """kind -> {sid: registration}, dropping the ones that no longer hold
        and the ones nobody has drawn from for `SEEN_MAX_S`. After a gap between
        passes, or a clock set back, every session gets that long again."""
        if self.aged_at is not None and not 0 <= now - self.aged_at <= PASS_GAP_S:
            self.age_from = now
        self.aged_at = now
        out = {}
        # A session with a child running is left alone whole: started beside it,
        # its other block would be computed apart and stay out of step.
        busy = {c["key"][1] for c in self.children}
        for kind in ("sl", "pane"):
            kd = obs_path(kind)
            out[kind] = {}
            try:
                names = sorted(os.listdir(kd))
            except OSError:
                continue
            for name in names:
                if not name.endswith(".reg"):
                    continue
                sid = name[:-4]
                if sid in busy:
                    continue
                reg = self.read_as(os.path.join(kd, name), "reg", parse_reg)
                seen = mtime_of(os.path.join(kd, sid + ".seen"))
                if reg is None or reg.get("sid") != sid or not sid_ok(sid) \
                        or not script_ok(reg.get("script", ""), KINDS[kind]["script"]) \
                        or (kind == "pane" and not index_ok(reg.get("index", ""))) \
                        or (kind == "sl" and not os.path.isfile(os.path.join(session_dir(), sid))) \
                        or (seen is not None and now - max(seen, self.age_from) > SEEN_MAX_S):
                    self.forget(kind, sid)
                    continue
                out[kind][sid] = reg
        return out

    def facts_due(self, kind, sid, sig, now):
        """`no`, `renew` or `compute` for one block on this pass."""
        st = self.facts.get((kind, sid))
        if st is None or st["sig"] != sig:
            return "compute"
        if st["retry"] is not None:
            return "no" if now < st["retry"] else "compute"
        text = self.text_of(obs_path(kind, sid + ".facts")) or ""
        exp, nxt = block_epoch(text, "expires"), block_epoch(text, "next")
        if exp is None or not 0 <= now - st["at"] < FACTS_RECOMPUTE_MAX_S \
                or (nxt is not None and now >= nxt):
            return "compute"
        if now < exp - self.period:
            return "no"
        return "compute" if nxt is None else "renew"

    def renew_facts(self, kind, sid, now):
        """Move an unchanged block's clock lines in place; False when the block
        is not one that can be renewed."""
        path = obs_path(kind, sid + ".facts")
        text = self.text_of(path) or ""
        rid = block_value(text, "rid")
        nxt = block_epoch(text, "next")
        if text.split("\n", 1)[0] != KINDS[kind]["head"] or nxt is None \
                or not rid or "/" in rid or rid in (".", ".."):
            return False
        exp = min(int(now) + FACTS_RENEW_S, nxt)
        hb = mtime_of(os.path.join(run_root(), rid, "watch.heartbeat"))
        # The status line calls the watcher gone by the block's `hb`, so the block
        # ends when that heartbeat would pass the age, as a computed one does. A
        # heartbeat already past it sets no end: it would be in the past.
        if hb is not None and int(now) - int(hb) <= HEARTBEAT_STALE_S:
            exp = min(exp, int(hb) + HEARTBEAT_STALE_S + 1)
        if exp <= (block_epoch(text, "expires") or 0):
            return True
        vals = {"computed": int(now), "expires": exp}
        if hb is not None:
            vals["hb"] = int(hb)
        text = block_with(text, vals)
        if text is None:
            return False
        try:
            write_atomic(path, text)
        except OSError:
            return False
        return True

    def recompute(self, now, waiting=0):
        # While a due tick is waiting for a slot, at most one recomputation runs,
        # and it goes to the eligible session whose last recomputation started
        # longest ago: a session whose inputs move while its child runs is
        # eligible again at once, and would otherwise take the one slot on every
        # pass ahead of every session sorted after it. A renewal starts nothing,
        # so it goes on whether or not there is room for a child.
        full = bool(waiting and self.children)
        self.pass_memo = {}
        self.read_used = set()
        regs = self.registrations(now)
        units = []
        for sid, reg in regs["sl"].items():
            if sid in regs["pane"] and joins(reg, regs["pane"][sid]):
                units.append((sid, (("sl", reg), ("pane", regs["pane"].pop(sid)))))
            else:
                units.append((sid, (("sl", reg),)))
        units += [(sid, (("pane", reg),)) for sid, reg in regs["pane"].items()]
        pick = None
        for sid, members in units:
            work = [(kind, reg, self.session_sig(kind, sid, reg, now)) for kind, reg in members]
            due = [self.facts_due(kind, sid, sig, now) for kind, _, sig in work]
            # The two blocks of a joined session are computed together, so that
            # their computations never fall out of step and cost twice.
            if "compute" not in due and all(
                    self.renew_facts(kind, sid, now)
                    for (kind, _, _), d in zip(work, due) if d == "renew"):
                continue
            full = full or not (waiting or self.tick_room())
            if full:
                continue
            if waiting:
                last = self.facts_started.get((work[0][0], sid), float("-inf"))
                if pick is None or last < pick[0]:
                    pick = (last, sid, work)
                continue
            self.start_unit(sid, work, now)
        self.drop_unread()
        if pick is not None:
            self.start_unit(pick[1], pick[2], now)

    def start_unit(self, sid, work, now):
        for kind, _, _ in work:
            self.facts_started[(kind, sid)] = now
        kind, reg, sig = work[0]
        self.start_facts(kind, sid, reg, sig, now, pair=work[1][1:] if len(work) > 1 else None)

    def forget(self, kind, sid):
        for ext in (".reg", ".facts", ".seen"):
            unlink_quiet(obs_path(kind, sid + ext))
        self.facts.pop((kind, sid), None)
        self.facts_started.pop((kind, sid), None)

    # ONE COMPUTATION SERVES A SESSION'S TWO BLOCKS. With `pair`, the pane's
    # registration and signature, the status line also leaves the pane's rows in
    # a file, and the pane that follows it takes them from there instead of
    # running the status line again. `rows` is that file for the pane's turn, and
    # `nxt` the `next` of the status line's block.
    def start_facts(self, kind, sid, reg, sig, now, pair=None, rows=None, nxt=None):
        k = KINDS[kind]
        env = {n[4:]: v for n, v in reg.items() if n.startswith("env.")}
        env["PATH"] = CHILD_PATH
        env[k["var"]] = "1"
        env["CC_FACTS_NEXT"] = "1"
        if pair:
            rows = obs_path(".%s.rows.%d" % (sid, self.pid))
            unlink_quiet(rows)
            env["CC_SL_PANE_ROWS_OUT"] = rows
        elif rows:
            env["CC_PANE_SL_ROWS"] = rows
        cwd = reg.get("cwd", "/")
        if not os.path.isdir(cwd):
            cwd = "/"
        out = obs_path(kind, ".%s.out.%d" % (sid, self.pid))
        if kind == "sl":
            argv = ["bash", reg["script"]]
            # Unescaped, so the path the status line reads back from this input is
            # the very string the harness hands it; an escaped non-ASCII letter
            # would make the key never match.
            data = (json.dumps({"session_id": sid, "transcript_path": reg.get("transcript", "")},
                               ensure_ascii=False) + "\n").encode("utf-8")
        else:
            argv = ["bash", reg["script"], sid]
            data = b""
        c = {"key": (kind, sid), "out": out, "sig": sig, "now": now, "pair": pair,
             "rows": rows, "next": nxt, "t0": time.monotonic()}
        try:
            fo = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            try:
                p = subprocess.Popen(argv, env=env, cwd=cwd, stdin=subprocess.PIPE, stdout=fo,
                                     stderr=subprocess.DEVNULL, start_new_session=True)
            finally:
                os.close(fo)
        except OSError as e:
            self.facts_failed(c, "기동 실패 — %s" % e)
            return
        try:
            p.stdin.write(data)
            p.stdin.close()
        except OSError:
            pass
        c["p"] = p
        self.children.append(c)

    def reap_children(self):
        # A finished status line may start its session's pane, so the list is
        # taken first and what is still running is put back in front.
        todo, self.children = self.children, []
        keep = []
        for c in todo:
            p = c["p"]
            if p.poll() is None:
                if time.monotonic() - c["t0"] > CHILD_TIMEOUT_S:
                    kill_group(p)
                    try:
                        p.wait(timeout=2)
                    except subprocess.SubprocessError:
                        keep.append(c)
                        continue
                    self.facts_failed(c, "시한 초과")
                    continue
                keep.append(c)
                continue
            self.facts_done(c)
        self.children = keep + self.children

    def facts_failed(self, c, why):
        kind, sid = c["key"]
        unlink_quiet(c["out"])
        if c["rows"]:
            unlink_quiet(c["rows"])
        log("사실 계산 실패 %s %s: %s" % (kind, sid, why))
        retry = time.time() + FAILED_RETRY_S
        self.facts[c["key"]] = {"sig": c["sig"], "retry": retry, "at": c["now"]}
        if c["pair"]:
            self.facts[("pane", sid)] = {"sig": c["pair"][1], "retry": retry, "at": c["now"]}

    def facts_done(self, c):
        kind, sid = c["key"]
        text = read_text(c["out"], 1 << 20)
        unlink_quiet(c["out"])
        if text is None or text.split("\n", 1)[0] != KINDS[kind]["head"]:
            self.facts_failed(c, "머리 줄이 맞지 않다")
            return
        if kind == "pane" and c["rows"]:
            unlink_quiet(c["rows"])
        # The run the status line chose decides when the pane changes too, also
        # when an older status line left no rows for it.
        if kind == "pane" and c["next"] is not None:
            exp = block_epoch(text, "expires")
            text = block_with(text, {"next": c["next"],
                                     "expires": min(exp or 0, c["next"])}) or text
        if "\ndormant\t1\n" in text or text.endswith("\ndormant\t1"):
            self.forget(kind, sid)
            log("등록 해제(휴면) %s %s" % (kind, sid))
        elif os.path.exists(obs_path(kind, sid + ".reg")):
            try:
                write_atomic(obs_path(kind, sid + ".facts"), text)
            except OSError as e:
                self.facts_failed(c, str(e))
                return
            self.facts[c["key"]] = {"sig": c["sig"], "retry": None, "at": c["now"]}
        if c["pair"]:
            reg, sig = c["pair"]
            rows = c["rows"] if os.path.isfile(c["rows"]) else None
            self.start_facts("pane", sid, reg, sig, c["now"], rows=rows,
                             nxt=block_epoch(text, "next"))

    def registered(self):
        for kind in ("sl", "pane"):
            try:
                if any(n.endswith(".reg") for n in os.listdir(obs_path(kind))):
                    return True
            except OSError:
                continue
        return False

    # -- the pass ------------------------------------------------------------

    def rotate_log(self):
        try:
            if os.fstat(1).st_size < LOG_CAP:
                return
            lp = obs_path("observer.log")
            os.replace(lp, lp + ".1")
            fd = os.open(lp, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
            os.dup2(fd, 1)
            os.dup2(fd, 2)
            os.close(fd)
        except OSError:
            pass

    def superseded(self):
        if time.monotonic() - self.started < SUPERSEDE_AFTER_S:
            return False
        rec = read_record()
        return rec is not None and rec["pid"] != self.pid

    def one_pass(self):
        now = time.time()
        self.rotate_log()
        beat()
        self.take_requests()
        self.apply_drops()
        due = []
        for run in list(self.runs.values()):
            due += self.observe(run, now)
        waiting = self.start_ticks(due, now)
        self.batch(now)
        self.apply_drops()
        self.reap_children()
        self.recompute(now, waiting)

    def serve(self):
        self.start()
        while not self.stopping:
            t0 = time.monotonic()
            try:
                self.one_pass()
            except Exception as e:  # noqa: BLE001 — one bad pass is logged, not fatal
                log("바퀴 실패: %s" % e)
            if self.superseded():
                log("다른 관측기가 기록을 가졌다")
                self.exit_reason = "대체"
                break
            if self.runs or self.children or self.registered():
                self.idle_since = time.monotonic()
            elif time.monotonic() - self.idle_since >= self.grace:
                log("유예 종료")
                self.exit_reason = "유예"
                break
            while not self.stopping and time.monotonic() - t0 < self.period:
                time.sleep(min(0.1, self.period))
        self.shutdown()
        return 0


def stat_sig(path):
    if not path:
        return None
    try:
        st = os.stat(path)
    except OSError:
        return None
    return (st.st_mtime_ns, st.st_size)


def dir_sig(path):
    try:
        names = sorted(os.listdir(path))
    except OSError:
        return None
    return tuple((n, stat_sig(os.path.join(path, n))) for n in names)


def relay_sig(path):
    """`relay.live` without its `refreshed=` value, which the waiting loop rewrites
    on every poll."""
    t = read_text(path)
    if t is None:
        return None
    return without_line(t, "refreshed=")


def without_line(text, head):
    return "\n".join(ln for ln in text.split("\n") if not ln.startswith(head))


def last_value(text, head):
    """What follows `head` on the last line that starts with it, blanks out."""
    v = ""
    for ln in text.split("\n"):
        if ln.startswith(head):
            v = "".join(ln[len(head):].split())
    return v


def line_alive(line):
    """Whether the pid a record's line holds, blanks out, answers."""
    p = "".join(line.split())
    return p.isdigit() and int(p) > 0 and pid_alive(int(p))


def list_files(d):
    """(name, stat) of each regular file in a directory, by name; none when it
    cannot be read. A dot name and a `.tmp.` name are files being written."""
    out = []
    try:
        with os.scandir(d) as it:
            for e in it:
                if e.name.startswith(".") or ".tmp." in e.name:
                    continue
                try:
                    st = e.stat()
                except OSError:
                    continue
                if stat.S_ISREG(st.st_mode):
                    out.append((e.name, st))
    except OSError:
        return []
    return sorted(out, key=lambda f: f[0])


# The run files whose text is taken apart whatever their size.
READ_APART = ("watch.heartbeat", "relay.live", "watch.relay-seen")
GROWTH_RE = re.compile(r"마지막성장=([0-9]+)")
STALL_RE = re.compile(r"(?:^|[;\s])STALL=([0-9]+)")


def segment_worktrees(text):
    """segment -> the worktree its last `segment` row in a ledger names."""
    out = {}
    for ln in text.split("\n"):
        if not ln.startswith("- `segment` "):
            continue
        seg, wt = [], ""
        for f in ln.split("|")[1:]:
            f = f.strip()
            if f.startswith("id="):
                seg.append(f[len("id="):])
            elif f.startswith("워크트리="):
                wt = f[len("워크트리="):]
        for s in seg:
            out[s] = wt
    return out


def joins(sl, pane):
    """Whether one computation can serve a session's status line and pane: the
    same script directory and the same value of every input both are given."""
    return os.path.dirname(sl["script"]) == os.path.dirname(pane["script"]) \
        and all(sl.get("env." + k) == pane.get("env." + k) for k in SL_KEYS if k in PANE_KEYS)


def block_value(text, key):
    """The value of a facts block's one `key` line, or None."""
    got = [ln[len(key) + 1:] for ln in text.split("\n") if ln.startswith(key + "\t")]
    return got[0] if len(got) == 1 else None


def block_epoch(text, key):
    v = block_value(text, key)
    return int(v) if v is not None and v.isdigit() else None


def block_with(text, vals):
    """The block with those keys' values replaced and every other byte kept, or
    None when a key is not on exactly one line."""
    if any(block_value(text, k) is None for k in vals):
        return None
    out = []
    for ln in text.split("\n"):
        k = ln.partition("\t")[0]
        out.append("%s\t%d" % (k, vals[k]) if k in vals and ln != k else ln)
    return "\n".join(out)


def borrow_path(reg):
    base = reg.get("env.XDG_STATE_HOME") or ""
    if base:
        p = os.path.join(base, "cc-lane", "borrow.json")
    else:
        home = reg.get("env.HOME") or ""
        p = os.path.join(home, ".local", "state", "cc-lane", "borrow.json") if home else ""
    return p if p.startswith("/") else ""


def parse_reg(t):
    out = {}
    for ln in t.split("\n"):
        if not ln:
            continue
        k, sep, v = ln.partition("=")
        if not sep:
            return None
        out[k] = v
    return out


def parent_note():
    """`<ppid>:<the parent's command name>`, `?` for a name `ps` did not give."""
    ppid = os.getppid()
    name = ""
    try:
        r = subprocess.run(["ps", "-o", "comm=", "-p", str(ppid)], stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=5)
        name = os.path.basename(r.stdout.decode("utf-8", "replace").strip())
    except (OSError, subprocess.SubprocessError):
        name = ""
    return "%d:%s" % (ppid, "".join(name.split()) or "?")


def serve(argv):
    d = Daemon(int(argv[0]) if argv and argv[0].isdigit() else None)

    def on_signal(signum, frame):
        d.signum = signum
        d.stopping = True
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(s, on_signal)
    return d.serve()


def main(argv):
    if not argv:
        sys.stderr.write(__doc__)
        return 2
    cmd, rest = argv[0], argv[1:]
    if cmd == "ensure":
        opts = parse_ensure(rest)
        return ensure(opts if opts is not None else {})
    if cmd == "status":
        return status()
    if cmd == "stop":
        return stop()
    if cmd == "adopt":
        return adopt(rest)
    if cmd == "serve":
        return serve(rest)
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
