#!/usr/bin/env python3
"""Report how long runs waited in the host queue, from its start records.

    measure-host-queue.py --queue-dir DIR --since ISO [--until ISO]
                          [--repo OWNER/NAME] [--spot-usage-dir DIR]
                          [--stamp-dir DIR]

This is NOT a gate. Nothing here passes or fails a change; the output is a
Markdown report a person pastes into an issue. `make test` runs this script
against synthetic records only, never against a real queue.

Arguments:

  --queue-dir   the host queue directory, the parent of `starts/`. It has no
                default: one pointing at a real home directory would let the
                fixture test pass on a machine that happens to hold records.
  --since       the first moment of the period (ISO 8601, UTC without an offset)
  --until       the moment the period ends before (default now)
  --repo        the repository counted by itself beside the whole (default
                Nharu/cc-cmds)
  --spot-usage-dir
                the directory of the spot usage records, `<yyyymm>.tsv`. Without
                it the spot cost is `없음`; no location is guessed.
  --stamp-dir   the directory of the check-push stamps, `cc-cmds-check-push` in
                the common git directory. Without it the stamp count is `없음`.

What it reads: every `starts/<yyyymm>.tsv` from the month of `--since` on. An
event is never earlier than its request, so an earlier file holds no request of
the period; a later one may hold the start of a request made before `--until`,
so there is no upper bound. A line is one event in 13 tab-separated columns:

  v1, event (시작 or 포기), time, request time, place, class, weight, light
  (0 or 1), kind, repository, key, reason, run id

A line whose first column is not `v1` is counted as an unknown version and
skipped; a `v1` line without 13 columns, or whose event, times or light value
are not of those forms, is counted as malformed and skipped.

What it counts: the lines whose request time is in `[since, until)`. The wait is
the event's time minus the request time (0 when the clock was set back between
them), and 600 seconds sharp is within ten minutes. A line of kind `ci` is a CI
job whatever its weight; of the others, light = 1 is a light run and the rest
are heavy ones. The ratio, the median and the 90th percentile share one
denominator: every 시작 and every 포기 after more than 600 seconds. A 포기 within
600 seconds is only counted. Places and reasons are those of the 시작 lines of
heavy runs.

A request may take more than one line: a caller with a time limit gives up and
queues again with the time of its first request, so every round it gave up
leaves a 포기 of its own. A 포기 is therefore left out when a later line of any
file read has the same request time, key, kind and repository; the last line
says how the request ended. Only a 포기 is left out, never a 시작, and never a
line whose key is `-`, which says nothing of the run.

Unregistered runs: the heavy 시작 lines whose reason is exactly `맥-남김:미등록`
over all heavy 시작 lines, of every repository. Other reasons of a run that
stayed, `맥-남김:레포밖` among them, are only in the denominator.

Runs kept on the Mac by the monthly cap: the heavy 시작 lines whose reason is
exactly `맥-스팟불가:상한` (known before sending) or `맥-복귀:상한` (met while
reserving), shown by themselves as well as in the heavy table. The reason `상한`
is also left when the usage record could not be read or written, not only when the
cap was reached, and a start record cannot tell the two apart. A 포기 line has no
reason, so none is in this ratio, not even one after more than 600 seconds.

Spot cost: the one usage file of the UTC month `--until` is in. The first moment
of a month is in the new month; for the cost of a past month give an `--until`
inside it. The last line of a run id counts, with its final cost, or its reserved
cost while the final one is `-`. The spot runner refuses a record with any
malformed line, so one such line (an unfinished last line too) gives `읽지 못함`
and their number instead of a sum. No file for the month is 0 runs.

Spot stamps: the files named by a tree hash that hold the line `장소=스팟` and an
`at=` time in `[since, until)`. This is how many are there now, not how many were
ever made: checking a tree again removes or replaces its stamp. A spot stamp whose
`at=` is missing or unreadable is counted apart.

Statistics: the median of an even count is the mean of the middle two; p90 is
the ceil(0.9 n)-th sorted value; percentages and seconds are rounded half up.

Exit codes: 0 when the report was printed, 2 for a usage error, a missing
`--queue-dir`, or a given `--spot-usage-dir` or `--stamp-dir` that is not a
directory. A queue directory without records gives a report of `없음`, and a
malformed usage record still exits 0. It writes the report to stdout only and
creates no file.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import collections  # noqa: E402
import datetime  # noqa: E402
import decimal  # noqa: E402
import math  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402

UTC = datetime.timezone.utc
DEFAULT_REPO = "Nharu/cc-cmds"
VERSION = "v1"
COLUMNS = 13
START, GIVE_UP = "시작", "포기"
LIMIT = 600
FILE_RE = re.compile(r"^(\d{6})\.tsv$", re.ASCII)
EPOCH_RE = re.compile(r"^\d{1,12}$", re.ASCII)
HEAVY, CI, LIGHT = "무거운 실행", "CI 잡", "가벼운 실행"
NONE = "없음"
CAP_REASONS = ("맥-스팟불가:상한", "맥-복귀:상한")
UNREGISTERED = "맥-남김:미등록"

# One line of a spot usage record, its newline included: v1, run id, repository,
# instance id, type, launch time, end time, USD per hour, reserved USD, final USD,
# state. The forms are those the spot runner accepts.
MONEY = r"[0-9]+(?:\.[0-9]{1,4})?"
USAGE_RE = re.compile(
    r"v1\t([0-9a-f]{32})\t[^\t\n]+\t(?:-|i-[0-9a-f]+)\t[^\t\n]+\t[0-9]+\t(?:-|[0-9]+)"
    r"\t" + MONEY + r"\t(" + MONEY + r")\t(-|" + MONEY + r")"
    r"\t(?:예약|실행중|완료|중단|시간초과|기동실패|유실)\n")
STAMP_RE = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})")
SPOT_STAMP = "장소=스팟"

ISO_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|[+-]\d{2}:?\d{2})?$")

Row = collections.namedtuple("Row", "event wait place group repo reason")
Cost = collections.namedtuple("Cost", "total runs reserved malformed")
Stamps = collections.namedtuple("Stamps", "count unreadable")


def parse_iso(text):
    """Parse an ISO 8601 UTC time (`Z`, an offset, or none meaning UTC)."""
    m = ISO_RE.match(text.strip())
    if not m:
        return None
    y, mo, d, h, mi, s, frac, tz = m.groups()
    micro = int((frac or "0")[:6].ljust(6, "0"))
    t = datetime.datetime(int(y), int(mo), int(d), int(h), int(mi), int(s or 0), micro, tzinfo=UTC)
    if tz and tz != "Z":
        sign = 1 if tz[0] == "+" else -1
        digits = tz[1:].replace(":", "")
        t -= sign * datetime.timedelta(hours=int(digits[:2]), minutes=int(digits[2:]))
    return t


def fmt_iso(t):
    return t.astimezone(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


# ---- statistics -------------------------------------------------------------

def median(values):
    v = sorted(values)
    n = len(v)
    if n == 0:
        return None
    if n % 2:
        return v[n // 2]
    return (v[n // 2 - 1] + v[n // 2]) / 2.0


def p90(values):
    v = sorted(values)
    if not v:
        return None
    return v[int(math.ceil(0.9 * len(v))) - 1]


def fmt_wait(seconds):
    s = int(math.floor(seconds + 0.5))
    return "%d분 %d초" % (s // 60, s % 60)


def fmt_med_p90(values):
    if not values:
        return NONE
    return "%s / %s" % (fmt_wait(median(values)), fmt_wait(p90(values)))


def fmt_percent(num, den):
    if den == 0:
        return NONE
    return "%d%%" % int(math.floor(100.0 * num / den + 0.5))


def fmt_ratio(num, den):
    if den == 0:
        return NONE
    return "%s (%d/%d)" % (fmt_percent(num, den), num, den)


# ---- records ----------------------------------------------------------------

def group_of(kind, light):
    if kind == "ci":
        return CI
    return LIGHT if light == "1" else HEAVY


def read_records(starts, since, until):
    """Return (rows of the period, unknown-version lines, malformed lines)."""
    first = since.strftime("%Y%m")
    lo, hi = since.timestamp(), until.timestamp()
    found, last, unknown, malformed = [], {}, 0, 0
    try:
        names = sorted(os.listdir(starts))
    except (FileNotFoundError, NotADirectoryError):
        names = []
    for name in names:
        m = FILE_RE.match(name)
        if not m or m.group(1) < first:
            continue
        with open(os.path.join(starts, name), encoding="utf-8", errors="replace", newline="\n") as f:
            for line in f:
                cols = line.rstrip("\n").split("\t")
                if cols[0] != VERSION:
                    unknown += 1
                    continue
                if (len(cols) != COLUMNS or cols[1] not in (START, GIVE_UP) or cols[7] not in ("0", "1")
                        or not EPOCH_RE.match(cols[2]) or not EPOCH_RE.match(cols[3])):
                    malformed += 1
                    continue
                at, asked = int(cols[2]), int(cols[3])
                if lo <= asked < hi:
                    request = (asked, cols[10], cols[8], cols[9])
                    order = (at, len(found))
                    last[request] = max(order, last.get(request, order))
                    found.append((request, order, Row(cols[1], max(0, at - asked), cols[4],
                                                      group_of(cols[8], cols[7]), cols[9], cols[11])))
    rows = [row for request, order, row in found
            if row.event == START or request[1] == "-" or order == last[request]]
    return rows, unknown, malformed


def read_spot_cost(usage_dir, until):
    """Return the Cost of the UTC month `until` is in."""
    last, malformed = {}, 0
    try:
        with open(os.path.join(usage_dir, until.strftime("%Y%m") + ".tsv"),
                  encoding="utf-8", errors="replace", newline="\n") as f:
            for line in f:
                m = USAGE_RE.fullmatch(line)
                if m:
                    last[m.group(1)] = m.group(2, 3)
                else:
                    malformed += 1
    except FileNotFoundError:
        pass
    total = sum((decimal.Decimal(held if final == "-" else final) for held, final in last.values()),
                decimal.Decimal(0))
    return Cost(total, len(last), sum(final == "-" for _, final in last.values()), malformed)


def read_spot_stamps(stamp_dir, since, until):
    """Return the Stamps of spot runs that are there now."""
    count = unreadable = 0
    for name in os.listdir(stamp_dir):
        path = os.path.join(stamp_dir, name)
        if not STAMP_RE.fullmatch(name) or not os.path.isfile(path):
            continue
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                lines = f.read().split("\n")
        except FileNotFoundError:  # a running check-push removed it
            continue
        if SPOT_STAMP not in lines:
            continue
        try:
            at = parse_iso(next((line[3:] for line in lines if line.startswith("at=")), ""))
        except ValueError:
            at = None
        if at is None:
            unreadable += 1
        elif since <= at < until:
            count += 1
    return Stamps(count, unreadable)


# ---- report -----------------------------------------------------------------

def wait_cells(rows):
    late = [r for r in rows if r.event == GIVE_UP and r.wait > LIMIT]
    early = [r for r in rows if r.event == GIVE_UP and r.wait <= LIMIT]
    counted = [r for r in rows if r.event == START] + late
    in_time = [r for r in counted if r.wait <= LIMIT]
    return "%d | %s | %s | %d | %d" % (len(rows), fmt_ratio(len(in_time), len(counted)),
                                       fmt_med_p90([r.wait for r in counted]), len(late), len(early))


def cap_cells(rows):
    waits = [r.wait for r in rows if r.group == HEAVY and r.event == START and r.reason in CAP_REASONS]
    return "%d | %s | %s" % (len(waits), fmt_ratio(sum(w <= LIMIT for w in waits), len(waits)), fmt_med_p90(waits))


def unregistered_line(rows):
    reasons = [r.reason for r in rows if r.group == HEAVY and r.event == START]
    num, den = reasons.count(UNREGISTERED), len(reasons)
    return "미등록 비율: %d/%d (%s)" % (num, den, fmt_percent(num, den))


def fmt_cost(cost):
    if cost is None:
        return NONE
    if cost.malformed:
        return "읽지 못함 (맞지 않는 줄 %d개)" % cost.malformed
    return "%s USD (실행 %d개 · 예약값으로 센 것 %d개)" % (format(cost.total, ".4f"), cost.runs, cost.reserved)


def render(rows, unknown, malformed, cost, stamps, args, since, until, now):
    scopes = [("전체", rows), (args.repo, [r for r in rows if r.repo == args.repo])]
    head = "요청 수 | 10분 안 시작 | 대기 중앙값 / 상위 10% | 10분 넘겨 포기 | 10분 안 포기(비율에서 뺌) |"
    out = ["## 호스트 큐 대기 (%s)" % fmt_iso(now), "",
           "기간: %s ~ %s (요청 시각 기준)" % (fmt_iso(since), fmt_iso(until)), ""]

    out += ["### 무거운 실행", "| 범위 | " + head, "|---|---|---|---|---|---|"]
    for scope, part in scopes:
        out.append("| %s | %s |" % (scope, wait_cells([r for r in part if r.group == HEAVY])))
    out.append("")

    out += ["### 비율에 넣지 않은 실행", "| 구분 | 범위 | " + head, "|---|---|---|---|---|---|---|"]
    for group in (CI, LIGHT):
        for scope, part in scopes:
            out.append("| %s | %s | %s |" % (group, scope, wait_cells([r for r in part if r.group == group])))
    out.append("")

    out += ["### 무거운 실행이 시작한 장소와 배치 사유", "| 범위 | 구분 | 값 | 시작 수 |", "|---|---|---|---|"]
    for scope, part in scopes:
        begun = [r for r in part if r.group == HEAVY and r.event == START]
        for label, values in (("장소", [r.place for r in begun]), ("사유", [r.reason for r in begun])):
            counts = collections.Counter(values)
            for value in sorted(counts, key=lambda v: (-counts[v], v)):
                out.append("| %s | %s | %s | %d |" % (scope, label, value.replace("|", "\\|"), counts[value]))
            if not counts:
                out.append("| %s | %s | %s | 0 |" % (scope, label, NONE))
    out += ["", unregistered_line(rows), ""]

    out += ["### 세지 않은 것",
            "- 모르는 버전 %d줄 · 형식이 맞지 않는 줄 %d줄" % (unknown, malformed),
            "- 아직 기다리는 요청은 줄이 없어 세지 않음", ""]

    out += ["### 월 상한 때문에 맥에서 돈 무거운 실행",
            "| 범위 | 시작 수 | 10분 안 시작 | 대기 중앙값 / 상위 10% |", "|---|---|---|---|"]
    for scope, part in scopes:
        out.append("| %s | %s |" % (scope, cap_cells(part)))
    out += ["- 포기한 요청은 기록에 사유가 없어 넣지 않음", ""]

    out += ["### 스팟 비용과 도장", "| 항목 | 값 |", "|---|---|",
            "| 스팟 비용 (UTC %s) | %s |" % (until.strftime("%Y-%m"), fmt_cost(cost)),
            "| 기간 안 스팟 도장 수 | %s |" % (NONE if stamps is None else stamps.count),
            "- 비용은 그 달 전체의 사용 기록 합계이고, 확정 비용이 없는 실행은 예약값으로 셈",
            "- 도장은 지금 남아 있는 것만 셈 · 시각을 읽지 못한 스팟 도장 %d개" % (stamps.unreadable if stamps else 0)]
    return "\n".join(out) + "\n"


def arg_time(text, name):
    try:
        t = parse_iso(text)
    except ValueError:
        t = None
    if t is None:
        raise ValueError("%s 를 ISO 8601 로 읽지 못함" % name)
    return t


def main(argv=None):
    p = argparse.ArgumentParser(description="Report how long runs waited in the host queue.")
    p.add_argument("--queue-dir", required=True)
    p.add_argument("--since", required=True)
    p.add_argument("--until")
    p.add_argument("--repo", default=DEFAULT_REPO)
    p.add_argument("--spot-usage-dir")
    p.add_argument("--stamp-dir")
    args = p.parse_args(argv)
    now = datetime.datetime.now(UTC)
    try:
        since = arg_time(args.since, "--since")
        until = arg_time(args.until, "--until") if args.until else now
        if since >= until:
            raise ValueError("--since 가 --until 보다 이르지 않음")
        if not os.path.isdir(args.queue_dir):
            raise ValueError("--queue-dir 가 디렉터리가 아님 — %s" % args.queue_dir)
        for name, path in (("--spot-usage-dir", args.spot_usage_dir), ("--stamp-dir", args.stamp_dir)):
            if path is not None and not os.path.isdir(path):
                raise ValueError("%s 가 디렉터리가 아님 — %s" % (name, path))
        rows, unknown, malformed = read_records(os.path.join(args.queue_dir, "starts"), since, until)
        cost = None if args.spot_usage_dir is None else read_spot_cost(args.spot_usage_dir, until)
        stamps = None if args.stamp_dir is None else read_spot_stamps(args.stamp_dir, since, until)
    except (ValueError, OSError) as e:
        sys.stderr.write("measure-host-queue: %s\n" % e)
        return 2
    sys.stdout.write(render(rows, unknown, malformed, cost, stamps, args, since, until, now))
    return 0


if __name__ == "__main__":
    sys.exit(main())
