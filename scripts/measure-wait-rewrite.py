#!/usr/bin/env python3
"""Measure what implementation leads pay to write their context to the cache again after a wait.

    measure-wait-rewrite.py --from YYYYMMDD --to YYYYMMDD [--run-root DIR]
                            [--exclude-run RUN_ID ...]
                            [--keepalive any|absent|present] [--simulate]

This is NOT a gate. Nothing here passes or fails a change; it prints values and
a person reads them. `make test` runs this script against synthetic run
directories only, always with `--run-root`, never against real run logs.

What it reads, per run directory `<run root>/<YYYYMMDD>-<8 hex>` whose date
lies in the window (both ends included):

  ledger-path      the path of the run's ledger. Its `stage-result` rows pick
                   the stages: `종류` is `implement` or `lead-fix`, or the row
                   has no `종류` (the driver's rows) and `스테이지` is `S4` or
                   `S5F`.
  stage logs       `log/<파견 id>#<실행 버전>.json`, or
                   `log/<스테이지>#<실행 버전>.json` for a row with no
                   `파견 id`. Every line is parsed as JSON; no key order is
                   assumed.
  keepalive files  the stage log's path with `.keepalive.tsv` for `.json`:
                   `<UTC time>\\t<깨움|완료|교체|상한>\\t<wake count>` per line,
                   written by plugins/cc-cmds/hooks/stage-cache-keepalive.sh.

`--keepalive` keeps the runs whose plugin copy holds that hook (`present`) or
does not, a run with no plugin copy included (`absent`).

A REQUEST is the group of lead lines that share a message id; lines of a
subagent (`parent_tool_use_id`) and the CLI's own `<synthetic>` messages are
left out. Its time is the first such line's. The LEAD RECORDS are the lead's
assistant lines and tool results.

A REWRITE is a request with all three of: more than 290 seconds since the
previous lead record, more than 30,000 cache write tokens, and cache reads
below 60% of the previous request's reads plus writes. A request that follows a
tool call which itself took that long is not one, since its last record is the
tool result; it is counted apart as a rewrite while a tool call was open. The
first request of a log has no previous request and is never a rewrite.

THE REPORTED COST is the last `total_cost_usd` of each log less the value an
earlier attempt of the same session had reached, since a resumed session goes
on counting. A value below the earlier one means the count restarted, and the
whole value is taken.

A KEEPALIVE REQUEST is the first lead request at or after a `깨움` line, before
the next one and within one wake period. A hit is one that read at least 60% of
the previous request's reads plus writes. Its cost leaves out uncached input,
which is a few tokens.

`--simulate` replays fixed values that are constants here and not options, so
that they cannot be moved after a result was seen. It covers every wait of more
than 240 seconds after a turn that ended with no tool call. The wakes a wait
needs are its length divided by 240, rounded down; up to 30 of them avoid the
wait's rewrite, and a longer wait pays for 30 and avoids nothing.

Output is one `key=value` line each; `-` is a value that cannot be computed.
`건너뜀` adds up run directories without a readable ledger, missing logs and
lines that cannot be parsed. Exit codes: 0 when at least one stage was
measured, 1 when none was (the lines are still printed), 2 for a usage error.
It writes to stdout only and creates no file.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import datetime  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402
from collections import Counter  # noqa: E402

KINDS = {"implement", "lead-fix"}
DRIVER_STAGES = {"S4", "S5F"}
GAP_SECS = 290
WRITE_TOKENS = 30000
HIT_PCT = 60

WAKE_PERIOD = 240
WAKE_CAP = 30
WAKE_WRITE_TOKENS = 250
WAKE_OUT_TOKENS = 10

# Dollars per million tokens.
PRICE_READ = 0.2
PRICE_WRITE_5M = 5.0
PRICE_WRITE_1H = 8.0
PRICE_OUT = 20.0

BINS = [("5-10분", 600), ("10-30분", 1800), ("30-60분", 3600), ("60분 초과", None)]
RUN_RE = re.compile(r"^(\d{8})-[0-9a-f]{8}$")
ROW_PREFIX = "- `stage-result`"
HOOK_IN_RUN = os.path.join("plugin", "cc-cmds", "hooks", "stage-cache-keepalive.sh")


def date_arg(s):
    if not re.match(r"^\d{8}$", s):
        raise argparse.ArgumentTypeError("expected YYYYMMDD, got %r" % s)
    try:
        datetime.datetime.strptime(s, "%Y%m%d")
    except ValueError:
        raise argparse.ArgumentTypeError("not a calendar date: %r" % s)
    return s


def default_run_root():
    state = os.environ.get("XDG_STATE_HOME") or os.path.join(os.path.expanduser("~"), ".local", "state")
    return os.path.join(state, "cc-cmds", "run")


def parse_time(s):
    """Epoch seconds of an ISO 8601 time, or None."""
    try:
        t = datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
    except (AttributeError, ValueError):
        return None
    if t.tzinfo is None:
        t = t.replace(tzinfo=datetime.timezone.utc)
    return t.timestamp()


def read_stages(ledger):
    """The stages of one ledger in row order, one per log name; the last row of a name wins."""
    stages = {}
    with open(ledger, encoding="utf-8", errors="replace") as f:
        for line in f:
            if not line.startswith(ROW_PREFIX):
                continue
            fl = {}
            for p in line.rstrip("\n").split(" | ")[1:]:
                if "=" in p:
                    k, v = p.split("=", 1)
                    fl[k.strip()] = v.strip()
            kind = fl.get("종류")
            if not (kind in KINDS or (kind is None and fl.get("스테이지") in DRIVER_STAGES)):
                continue
            name = "%s#%s" % (fl.get("파견 id") or fl.get("스테이지", ""), fl.get("실행 버전", ""))
            stages[name] = {"sid": fl.get("세션 id", ""), "class": fl.get("종단 부류") or "(빈 부류)"}
    return stages


def count(u, key):
    v = u.get(key)
    return v if isinstance(v, (int, float)) else 0


class Request(object):
    """One model request of the lead, with what came right before it."""

    def __init__(self, at, usage, prev, last_record, last_assistant):
        self.at = at
        self.read = count(usage, "cache_read_input_tokens")
        cc = usage.get("cache_creation")
        cc = cc if isinstance(cc, dict) else {}
        self.write_1h = count(cc, "ephemeral_1h_input_tokens")
        self.write = max(count(usage, "cache_creation_input_tokens"),
                         self.write_1h + count(cc, "ephemeral_5m_input_tokens"))
        self.out = count(usage, "output_tokens")
        self.tools = set()
        self.unanswered = set()
        self.prev = prev
        # Read now: the previous request's calls can still be answered later.
        self.prev_open = bool(prev and prev.unanswered)
        self.gap = at - last_record if prev else 0
        self.gap_assistant = at - last_assistant if prev else 0

    def context(self):
        return self.read + self.write

    def cost(self):
        return ((self.write - self.write_1h) * PRICE_WRITE_5M + self.write_1h * PRICE_WRITE_1H
                + self.read * PRICE_READ + self.out * PRICE_OUT) / 1e6

    def hit(self):
        return bool(self.prev) and self.read * 100 >= self.prev.context() * HIT_PCT

    def writes_again(self):
        return bool(self.prev) and self.write > WRITE_TOKENS and not self.hit()

    def is_rewrite(self):
        return self.writes_again() and self.gap > GAP_SECS and not self.prev_open

    def is_open_rewrite(self):
        return (self.writes_again() and not self.is_rewrite()
                and bool(self.prev.tools) and self.gap_assistant > GAP_SECS)

    def ended_turn_wait(self):
        """Seconds the lead sat idle before this request, or None when the turn had not ended."""
        return self.gap if self.prev and not self.prev.tools else None


def read_log(path):
    """(requests in order, session id -> last total cost, lines that could not be read)."""
    requests, by_id, costs, bad = [], {}, {}, 0
    last_record = last_assistant = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if not line.strip():
                continue
            try:
                o = json.loads(line)
            except ValueError:
                bad += 1
                continue
            if not isinstance(o, dict):
                bad += 1
                continue
            kind = o.get("type")
            if kind == "result":
                if isinstance(o.get("total_cost_usd"), (int, float)):
                    costs[o.get("session_id") or ""] = o["total_cost_usd"]
                continue
            if kind == "stream_event":
                ev = o.get("event")
                if not isinstance(ev, dict) or ev.get("type") != "message_start":
                    continue
                msg = ev.get("message")
            elif kind in ("assistant", "user"):
                msg = o.get("message")
            else:
                continue
            if o.get("parent_tool_use_id") or not isinstance(msg, dict):
                continue
            content = msg.get("content")
            blocks = [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []
            at = parse_time(o.get("timestamp") or o.get("written_at"))

            if kind == "user":
                # An injected prompt comes with the request it opens, so counting
                # it as a record would hide the wait before it.
                answered = {b.get("tool_use_id") for b in blocks if b.get("type") == "tool_result"}
                if not answered:
                    continue
                for r in requests[-2:]:
                    r.unanswered -= answered
                if at is None:
                    bad += 1
                else:
                    last_record = at
                continue

            if at is None:
                bad += 1
                continue
            mid = msg.get("id")
            if mid and msg.get("model") != "<synthetic>":
                usage = msg.get("usage") if isinstance(msg.get("usage"), dict) else {}
                r = by_id.get(mid)
                if r is None:
                    r = Request(at, usage, requests[-1] if requests else None, last_record, last_assistant)
                    by_id[mid] = r
                    requests.append(r)
                r.out = max(r.out, count(usage, "output_tokens"))
                ids = {b.get("id") for b in blocks if b.get("type") == "tool_use"}
                r.unanswered |= ids - r.tools
                r.tools |= ids
            last_record = last_assistant = at
    return requests, costs, bad


def read_wakes(path):
    """(whether the file is there, times of its wake lines, lines that could not be read)."""
    if not os.path.isfile(path):
        return False, [], 0
    wakes, bad = [], 0
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            cols = line.rstrip("\n").split("\t")
            at = parse_time(cols[0])
            if len(cols) != 3 or at is None:
                bad += 1
            elif cols[1] == "깨움":
                wakes.append(at)
    return True, sorted(wakes), bad


def keepalive_requests(requests, wakes):
    out, i = [], 0
    for n, wake in enumerate(wakes):
        end = wake + WAKE_PERIOD
        if n + 1 < len(wakes):
            end = min(end, wakes[n + 1])
        while i < len(requests) and requests[i].at < wake:
            i += 1
        if i < len(requests) and requests[i].at < end:
            out.append(requests[i])
            i += 1
    return out


def rewrite_cost(r):
    return r.write * PRICE_WRITE_5M / 1e6


def simulate(requests):
    """(wakes, wake cost, saving, cost of the rewrites avoided)."""
    wakes = 0
    wake_cost = saving = avoided = 0.0
    for r in requests:
        wait = r.ended_turn_wait()
        if wait is None or wait <= WAKE_PERIOD:
            continue
        ctx = r.prev.context()
        need = int(wait // WAKE_PERIOD)
        n = min(need, WAKE_CAP)
        wakes += n
        wake_cost += n * (ctx * PRICE_READ + WAKE_WRITE_TOKENS * PRICE_WRITE_5M
                          + WAKE_OUT_TOKENS * PRICE_OUT) / 1e6
        if need <= WAKE_CAP and r.is_rewrite():
            avoided += rewrite_cost(r)
            saving += min(r.write, ctx - r.read) * (PRICE_WRITE_5M - PRICE_READ) / 1e6
    return wakes, wake_cost, saving, avoided


def usd(v):
    return "%.4f" % v


def main(argv=None):
    ap = argparse.ArgumentParser(prog="measure-wait-rewrite.py", allow_abbrev=False,
                                 description="Measure cache rewrites after waits in implementation stages.")
    ap.add_argument("--from", dest="date_from", required=True, type=date_arg)
    ap.add_argument("--to", dest="date_to", required=True, type=date_arg)
    ap.add_argument("--run-root", default=None)
    ap.add_argument("--exclude-run", action="append", default=[])
    ap.add_argument("--keepalive", choices=["any", "absent", "present"], default="any")
    ap.add_argument("--simulate", action="store_true")
    args = ap.parse_args(argv)
    root = args.run_root or default_run_root()
    if not os.path.isdir(root):
        ap.error("not a directory: %s" % root)
    if args.date_from > args.date_to:
        ap.error("--from %s is later than --to %s" % (args.date_from, args.date_to))

    stages = runs = runs_kept = skipped = 0
    requests_all, rewrites, open_rewrites, keepalives = [], [], [], []
    classes = Counter()
    reported = 0.0
    reached = {}
    for run in sorted(os.listdir(root)):
        m = RUN_RE.match(run)
        if not m or not args.date_from <= m.group(1) <= args.date_to or run in args.exclude_run:
            continue
        run_dir = os.path.join(root, run)
        if args.keepalive != "any":
            present = os.path.isfile(os.path.join(run_dir, HOOK_IN_RUN))
            if present != (args.keepalive == "present"):
                continue
        try:
            with open(os.path.join(run_dir, "ledger-path"), encoding="utf-8") as f:
                rows = read_stages(f.readline().strip())
        except (OSError, UnicodeDecodeError):
            skipped += 1
            continue
        measured = kept = False
        for name, row in rows.items():
            base = os.path.join(run_dir, "log", name)
            if not os.path.isfile(base + ".json"):
                skipped += 1
                continue
            requests, costs, bad = read_log(base + ".json")
            has_file, wakes, bad_wakes = read_wakes(base + ".keepalive.tsv")
            skipped += bad + bad_wakes
            stages += 1
            measured = True
            kept = kept or has_file
            classes[row["class"]] += 1
            for sid, total in costs.items():
                sid = sid or row["sid"]
                before = reached.get(sid, 0.0)
                reported += total - before if total >= before else total
                reached[sid] = total
            requests_all.extend(requests)
            rewrites.extend(r for r in requests if r.is_rewrite())
            open_rewrites.extend(r for r in requests if r.is_open_rewrite())
            keepalives.extend(keepalive_requests(requests, wakes))
        runs += measured
        runs_kept += kept

    cost = sum(rewrite_cost(r) for r in rewrites)
    out = [("스테이지 수", stages),
           ("런 수", runs),
           ("유지 기록이 있는 런 수", runs_kept),
           ("재기록 수", len(rewrites)),
           ("재기록 비용", usd(cost)),
           ("보고 비용", usd(reported)),
           ("재기록 몫", "%.2f%%" % (100.0 * cost / reported) if reported else "-"),
           ("스테이지당 재기록", "%.3f" % (len(rewrites) / float(stages)) if stages else "-")]
    low = 0
    for label, high in BINS:
        out.append(("재기록 " + label,
                    sum(1 for r in rewrites if r.gap >= low and (high is None or r.gap < high))))
        low = high
    out += [("도구 호출 중 재기록 수", len(open_rewrites)),
            ("도구 호출 중 재기록 비용", usd(sum(rewrite_cost(r) for r in open_rewrites))),
            ("유지 요청 수", len(keepalives)),
            ("유지 요청 비용", usd(sum(r.cost() for r in keepalives))),
            ("유지 요청 읽기 적중 수", sum(1 for r in keepalives if r.hit()))]
    out += [("종단 부류 " + k, v) for k, v in sorted(classes.items())]
    if args.simulate:
        wakes, wake_cost, saving, avoided = simulate(requests_all)
        out += [("모의 전 재기록 비용", usd(cost)),
                ("모의 뒤 재기록 비용", usd(cost - avoided)),
                ("모의 깨움 수", wakes),
                ("모의 깨움 비용", usd(wake_cost)),
                ("모의 절감", usd(saving)),
                ("모의 순비용", usd(wake_cost - saving))]
    out.append(("건너뜀", skipped))
    print("\n".join("%s=%s" % kv for kv in out))
    return 0 if stages else 1


if __name__ == "__main__":
    sys.exit(main())
