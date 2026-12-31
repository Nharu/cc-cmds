"""observer_master — the resident observer's `master` job.

Every launcher used to keep a child of its own that ran the master stage every
two minutes. The stage reads the same base branches whoever runs it, so this
module asks for ONE round a period on the whole host, however many runs are
adopted, and goes round the runs so that no single pinned copy decides.

THE ROUND IS THE PINNED SCRIPT'S. `fleet.sh master-once <lane>` of the chosen
run detaches a process and returns at once; that process runs the master stage
and starts a repair run when one waits and a repair seat is free. The lane is
the argument the run was adopted with.

A RUN IS LET GO when it carries `done`, when its directory is gone, or when its
ledger has not moved for `CC_RUN_IDLE_EXIT_SECONDS`, the bound the `checks` job
keeps. A run whose pinned `fleet.sh` has no `master-once` is not taken: its
launcher's child goes on by itself.

THE PID FILE DOES NOT END IN `.pid`. The readers of a run directory take every
`*.pid` but `watch.pid` and `checks.pid` for a stage of the run.

python3 3.9, standard library only.
"""

import os
import threading

JOB = "master"
PID_FILE = "master.observer"
CALL_TIMEOUT_S = 30

# The period of the observer child (`FLEET_MASTER_INTERVAL_SECONDS`).
INTERVAL_S = 120
# After a call that failed, the next run is asked this soon.
RETRY_S = 10
DEFAULT_IDLE_EXIT_S = 86400.0

_mu = threading.Lock()
_runs = {}          # run directory -> when it was last asked, 0.0 for never
_next = [0.0]       # no call before this time


def _interval():
    """`INTERVAL_S`; `FLEET_MASTER_INTERVAL_TEST_SECONDS` may only shorten it."""
    t = os.environ.get("FLEET_MASTER_INTERVAL_TEST_SECONDS", "")
    if t.isdigit() and 0 < int(t) < INTERVAL_S:
        return int(t)
    return INTERVAL_S


def _idle_exit():
    try:
        v = float(os.environ.get("CC_RUN_IDLE_EXIT_SECONDS", ""))
        return v if v > 0 else DEFAULT_IDLE_EXIT_S
    except ValueError:
        return DEFAULT_IDLE_EXIT_S


def _ended(ctx, run, now):
    if not os.path.isdir(run) or os.path.exists(os.path.join(run, "done")):
        return True
    led = ctx.ledger_path(run)
    try:
        return led is not None and now - os.stat(led).st_mtime >= _idle_exit()
    except OSError:
        return False


def accepts(run):
    try:
        with open(os.path.join(run, "plugin", "cc-cmds", "orchestrator", "fleet.sh"),
                  "r", encoding="utf-8", errors="replace") as f:
            if any(line.strip().startswith("master-once)") for line in f):
                return None
    except OSError:
        pass
    return "런의 fleet.sh 에 master-once 가 없다"


def probes(run):
    return []


def tick(ctx, run, changed, now):
    if _ended(ctx, run, now):
        with _mu:
            _runs.pop(run, None)
        ctx.drop(run)
        return None
    with _mu:
        _runs.setdefault(run, 0.0)
        # A time further off than a period comes from a clock that was set back.
        if now < _next[0] <= now + _interval():
            return _next[0]
        _next[0] = now + _interval()
        order = sorted(_runs, key=lambda rd: (_runs[rd], rd))
    # The run asked longest ago that is still adopted; one that ended meanwhile
    # is dropped by its own tick.
    for rd in order:
        args = ctx.args(rd)
        if args and not _ended(ctx, rd, now):
            break
        with _mu:
            if rd != run:
                _runs.pop(rd, None)
    else:
        return now + _interval()
    with _mu:
        _runs[rd] = now
    rc, _ = ctx.call(rd, ["fleet.sh", "master-once", args[0]])
    with _mu:
        if rc != 0:
            _next[0] = now + min(RETRY_S, _interval())
        due = _next[0]
    if rc != 0:
        ctx.log("master-once 실패 %s rc=%s" % (rd, rc))
    return due
