#!/usr/bin/env python3
"""Re-measure unattended `make check-push` runs and the time from push to merge.

    measure-check-push.py --runs-root DIR --keep-dir DIR --repo OWNER/NAME
                          [--since ISO] [--bound ISO]... [--until ISO]
                          [--required-checks a,b,c]

This is NOT a gate. Nothing here passes or fails a change; the output is a
Markdown report a person pastes into an issue. `make test` runs this script
against synthetic fixtures only, never against real run history.

Arguments with no default pointing at a real home directory (a default would
let the fixture test pass on a machine that happens to hold run history):

  --runs-root   the directory holding one directory per run (`<run id>/log/`)
  --keep-dir    the directory the check-push output keeper writes
                (`<start>-<pid>.log`, format `cc-check-push-out v1`)
  --repo        the GitHub repository whose merged `seg/` pull requests are read

Intervals: `--since` (default 2026-12-04T00:00:00Z), each `--bound` (default
2026-12-10T21:36:00Z and 2026-12-12T06:47:00Z; giving any replaces both) and
`--until` (default now) cut `[since, b1)`, `[b1, b2)`, ..., `[bk, until)`. The
first interval is the baseline. A run of check-push goes into the interval of
its launch time, a pull request into the interval of its merge time; anything
outside every interval is dropped.

What it reads:

  run directory   every directory directly under the runs root holding `log/`.
                  One whose name starts with a date (YYYYmmdd) more than a day
                  before `--since` is skipped.
  stage log       `log/<stage>#<attempt>.json`, one JSON object per line, each
                  with `written_at`. A run of check-push is an assistant `Bash`
                  tool_use with `input.run_in_background` true whose command
                  holds `make check-push` followed by whitespace, a quote or the
                  end of the string (so `check-push-verify` and `check-items`
                  are not runs). Its launch time L is the `written_at` of the
                  `task_started` line (`is_backgrounded` true) with the same
                  `tool_use_id`; a tool_use with no such line is not counted.
                  Its end time E and status come from the last `task_updated`
                  line of that `task_id` carrying `patch.end_time` (milliseconds)
                  or `patch.status`, else from its `task_notification` line
                  (`written_at`, `status`); with neither, the run did not end.
                  `completed` is a pass, `failed` a failure.
  shift log       `log/shift-*.json` is not a run of check-push; it is read only
                  for push calls, as are the stage logs.
  host load       `host-load.jsonl` of the run directory: the `load1` of the
                  last sample at or before L and no more than 180 seconds
                  before it, else unknown.
  kept output     each `cc-check-push-out v1` file of `--keep-dir`. A run is
                  joined to the earliest unused file with the same run id, verb
                  `run`, start time S with L-5s <= S <= E (no upper bound for a
                  run that did not end), and a stage equal to the log's stage
                  unless the file's stage is `-`. Runs are joined in launch
                  order and a file is used once. A joined run gives its exit
                  code (the tail line `종료코드=`), whether it delegated for
                  saturation (a line starting `check-push: CI 몫(포화) — `),
                  its queue wait S-L and its check time E-S.
  pull requests   `gh pr list --state merged` entries whose head branch starts
                  with `seg/`; the run id is the branch without `seg/` and its
                  last `-<segment>`. The push time P is the result time of the
                  last non-error Bash call in that run's logs whose command
                  holds `git push` and the head branch and whose result was
                  written at or before the merge; failing that, the earliest
                  check suite `created_at` of the head commit (counted as a
                  fallback). The check end C is the latest `completed_at` of
                  the head commit's check runs named in `--required-checks`;
                  failing that, the latest of all its check runs (counted as a
                  fallback). push -> merge is M-P, the CI wait max(0, C-P).

Statistics: the median of an even count is the mean of the middle two; p90 is
the ceil(0.9 n)-th sorted value; durations are rounded half up to minutes. The
pass ratio is passes over ended runs minus runs whose exit code was 4; exit
code 4 is read from kept output only, so a run with no kept output has none.

Exit codes: 0 when the report was printed, 2 for a usage error. It writes the
report to stdout only and creates no file; a failed `gh` call prints one line
on stderr and leaves the pull request table empty.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import datetime  # noqa: E402
import json  # noqa: E402
import math  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402
import subprocess  # noqa: E402

UTC = datetime.timezone.utc
DEFAULT_SINCE = "2026-12-04T00:00:00Z"
DEFAULT_BOUNDS = ["2026-12-10T21:36:00Z", "2026-12-12T06:47:00Z"]
DEFAULT_REQUIRED = "lint-required,gate-required,notify-macos-required"
CHECK_PUSH_RE = re.compile(r"make check-push(?=[\s'\"]|$)")
STAGE_LOG_RE = re.compile(r"^(?!shift-)(.+#\d+)\.json$")
DELEGATE_PREFIX = "check-push: CI 몫(포화) — "
KEEP_MAGIC = "# cc-check-push-out v1"
LOAD_WINDOW = 180
JOIN_SLACK = 5
CLASSES = ["전체", "포화 위임", "로컬 끝까지", "출력 없음"]
LOAD_ROWS = ["27 미만", "27 ~ 108", "108 이상", "미상"]
NONE = "없음"

ISO_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})(?::(\d{2})(?:\.(\d+))?)?(Z|[+-]\d{2}:?\d{2})?$")


def parse_iso(text):
    """Parse an ISO 8601 UTC time (`Z`, an offset, or none meaning UTC)."""
    if not isinstance(text, str):
        return None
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


def from_ms(ms):
    try:
        return datetime.datetime.fromtimestamp(float(ms) / 1000.0, tz=UTC)
    except (TypeError, ValueError, OverflowError, OSError):
        return None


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


def minutes(seconds):
    return int(math.floor(seconds / 60.0 + 0.5))


def fmt_min(seconds):
    return NONE if seconds is None else "%d분" % minutes(seconds)


def fmt_med_p90(values):
    if not values:
        return NONE
    return "%s / %s" % (fmt_min(median(values)), fmt_min(p90(values)))


def pass_ratio(runs):
    """(passes, denominator): ended runs minus exit-code-4 runs."""
    ended = [r for r in runs if r["end"] is not None]
    denom = [r for r in ended if r["exit"] != 4]
    passes = [r for r in denom if r["status"] == "completed"]
    return len(passes), len(denom)


def fmt_pct(num, den):
    if den == 0:
        return NONE
    return "%d%%" % int(math.floor(100.0 * num / den + 0.5))


# ---- logs -------------------------------------------------------------------

def read_jsonl(path):
    try:
        f = open(path, encoding="utf-8", errors="replace")
    except OSError:
        return
    with f:
        for line in f:
            yield line


def scan_log(path):
    """Return (runs, pushes) found in one stream log.

    runs:   list of dicts with tool_use id, command, L, E, status (stage logs)
    pushes: list of (command, result time) for non-error `git push` calls
    """
    bash_bg = {}       # tool_use id -> command, for background check-push calls
    push_cmd = {}      # tool_use id -> command, for git push calls
    started = {}       # tool_use id -> (task id, L)
    updated = {}       # task id -> (E, status)
    notified = {}      # task id -> (E, status)
    pushes = []
    for line in read_jsonl(path):
        is_task = "task_started" in line or "task_updated" in line or "task_notification" in line
        is_use = '"tool_use"' in line and ("check-push" in line or "git push" in line)
        is_result = '"tool_result"' in line and push_cmd and any(k in line for k in push_cmd)
        if not (is_task or is_use or is_result):
            continue
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if not isinstance(obj, dict):
            continue
        written = parse_iso(obj.get("written_at"))
        typ = obj.get("type")
        if typ == "system":
            sub = obj.get("subtype")
            tid = obj.get("task_id")
            if sub == "task_started" and obj.get("is_backgrounded") is True and written:
                started[obj.get("tool_use_id")] = (tid, written)
            elif sub == "task_updated":
                patch = obj.get("patch") or {}
                end = from_ms(patch.get("end_time")) if patch.get("end_time") is not None else None
                status = patch.get("status")
                if end is not None or status in ("completed", "failed", "killed", "stopped"):
                    prev = updated.get(tid, (None, None))
                    updated[tid] = (end or prev[0] or written, status or prev[1])
            elif sub == "task_notification" and written:
                notified[tid] = (written, obj.get("status"))
        elif typ == "assistant":
            content = (obj.get("message") or {}).get("content") or []
            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict) or b.get("type") != "tool_use" or b.get("name") != "Bash":
                    continue
                inp = b.get("input") or {}
                cmd = inp.get("command")
                if not isinstance(cmd, str):
                    continue
                if inp.get("run_in_background") is True and CHECK_PUSH_RE.search(cmd):
                    bash_bg[b.get("id")] = cmd
                if "git push" in cmd:
                    push_cmd[b.get("id")] = cmd
        elif typ == "user":
            content = (obj.get("message") or {}).get("content") or []
            for b in content if isinstance(content, list) else []:
                if not isinstance(b, dict) or b.get("type") != "tool_result":
                    continue
                uid = b.get("tool_use_id")
                if uid in push_cmd and not b.get("is_error") and written:
                    pushes.append((push_cmd[uid], written))
    runs = []
    for uid, cmd in bash_bg.items():
        if uid not in started:
            continue
        tid, launched = started[uid]
        end, status = updated.get(tid, (None, None))
        if end is None:
            end, status = notified.get(tid, (None, None))
        runs.append({"id": uid, "command": cmd, "L": launched, "end": end, "status": status})
    return runs, pushes


def read_host_load(path):
    samples = []
    for line in read_jsonl(path):
        try:
            obj = json.loads(line)
        except ValueError:
            continue
        if not isinstance(obj, dict):
            continue
        at = parse_iso(obj.get("at"))
        load = obj.get("load1")
        if at is None or not isinstance(load, (int, float)):
            continue
        samples.append((at, float(load)))
    samples.sort(key=lambda s: s[0])
    return samples


def load_at(samples, launched):
    best = None
    for at, load in samples:
        if at > launched:
            break
        best = (at, load)
    if best is None or (launched - best[0]).total_seconds() > LOAD_WINDOW:
        return None
    return best[1]


def load_row(load):
    if load is None:
        return "미상"
    if load < 27:
        return "27 미만"
    if load < 108:
        return "27 ~ 108"
    return "108 이상"


def read_keep_file(path):
    """Parse one kept output file; None when it is not `cc-check-push-out v1`."""
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            lines = f.read().split("\n")
    except OSError:
        return None
    if not lines or lines[0].rstrip("\r") != KEEP_MAGIC:
        return None
    head = {}
    i = 1
    while i < len(lines) and lines[i] != "# 출력":
        key, sep, value = lines[i].partition("=")
        if sep:
            head[key] = value
        i += 1
    body = lines[i + 1:]
    tail = {}
    end_at = None
    for j in range(len(body) - 1, -1, -1):
        if body[j] == "# 끝":
            end_at = j
            break
    if end_at is not None:
        for line in body[end_at + 1:]:
            key, sep, value = line.partition("=")
            if sep:
                tail[key] = value
        body = body[:end_at]
    start = parse_iso(head.get("시작"))
    if start is None:
        return None
    code = tail.get("종료코드")
    return {
        "path": path,
        "S": start,
        "run": head.get("런", ""),
        "stage": head.get("스테이지", "-") or "-",
        "verb": head.get("동사", ""),
        "exit": int(code) if code is not None and code.strip().lstrip("-").isdigit() else None,
        "delegated": any(line.startswith(DELEGATE_PREFIX) for line in body),
    }


# ---- GitHub -----------------------------------------------------------------

def gh_json(args):
    """Run gh and decode its stdout, which `--paginate` may make several JSON values."""
    try:
        out = subprocess.run(["gh"] + args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True, check=False)
    except OSError as e:
        raise RuntimeError(str(e))
    if out.returncode != 0:
        raise RuntimeError((out.stderr.strip().splitlines() or ["rc=%d" % out.returncode])[-1])
    dec = json.JSONDecoder()
    text = out.stdout
    values = []
    pos = 0
    while True:
        while pos < len(text) and text[pos].isspace():
            pos += 1
        if pos >= len(text):
            break
        value, pos = dec.raw_decode(text, pos)
        values.append(value)
    return values


def collect_list(values, key):
    items = []
    for v in values:
        if isinstance(v, dict) and isinstance(v.get(key), list):
            items.extend(v[key])
        elif isinstance(v, list):
            items.extend(v)
    return items


# ---- report -----------------------------------------------------------------

def interval_of(t, edges):
    for i in range(len(edges) - 1):
        if edges[i] <= t < edges[i + 1]:
            return i
    return None


def build(args):
    since = parse_iso(args.since)
    until = parse_iso(args.until) if args.until else datetime.datetime.now(UTC)
    bounds = [parse_iso(b) for b in (args.bound or DEFAULT_BOUNDS)]
    if since is None or until is None or any(b is None for b in bounds):
        raise ValueError("시각을 ISO 8601 로 읽지 못함")
    edges = [since] + sorted(bounds) + [until]
    if any(edges[i] >= edges[i + 1] for i in range(len(edges) - 1)):
        raise ValueError("구간 경계가 since < bound… < until 순서가 아님")
    required = set(x.strip() for x in args.required_checks.split(",") if x.strip())
    nint = len(edges) - 1
    skip_before = (since - datetime.timedelta(days=1)).date()

    runs = []
    pushes = {}   # run id -> list of (command, time)
    try:
        names = sorted(os.listdir(args.runs_root))
    except OSError as e:
        raise ValueError("--runs-root 를 읽지 못함 — %s" % e)
    for name in names:
        logdir = os.path.join(args.runs_root, name, "log")
        if not os.path.isdir(logdir):
            continue
        m = re.match(r"^(\d{4})(\d{2})(\d{2})", name)
        if m:
            try:
                if datetime.date(int(m.group(1)), int(m.group(2)), int(m.group(3))) < skip_before:
                    continue
            except ValueError:
                pass
        samples = None
        for log in sorted(os.listdir(logdir)):
            if not log.endswith(".json"):
                continue
            found, push = scan_log(os.path.join(logdir, log))
            pushes.setdefault(name, []).extend(push)
            sm = STAGE_LOG_RE.match(log)
            if not sm:
                continue
            for r in found:
                if samples is None:
                    samples = read_host_load(os.path.join(args.runs_root, name, "host-load.jsonl"))
                r["run"] = name
                r["stage"] = sm.group(1)
                r["load"] = load_at(samples, r["L"])
                runs.append(r)

    keep = []
    try:
        keep_names = sorted(os.listdir(args.keep_dir))
    except OSError:
        keep_names = []
    for name in keep_names:
        if name.endswith(".log"):
            k = read_keep_file(os.path.join(args.keep_dir, name))
            if k is not None:
                keep.append(k)

    runs.sort(key=lambda r: (r["L"], r["run"], r["stage"], r["id"]))
    used = set()
    for r in runs:
        lo = r["L"] - datetime.timedelta(seconds=JOIN_SLACK)
        best = None
        for idx, k in enumerate(keep):
            if idx in used or k["run"] != r["run"] or k["verb"] != "run":
                continue
            if k["stage"] != "-" and k["stage"] != r["stage"]:
                continue
            if k["S"] < lo or (r["end"] is not None and k["S"] > r["end"]):
                continue
            if best is None or k["S"] < keep[best]["S"]:
                best = idx
        r["keep"] = keep[best] if best is not None else None
        if best is not None:
            used.add(best)
        r["exit"] = r["keep"]["exit"] if r["keep"] else None

    in_range = []
    for r in runs:
        i = interval_of(r["L"], edges)
        if i is not None:
            r["interval"] = i
            in_range.append(r)
    unlinked = sum(1 for idx, k in enumerate(keep)
                   if idx not in used and k["verb"] == "run" and since <= k["S"] < until)

    prs, pr_error = collect_prs(args, edges, required, pushes)
    return {"edges": edges, "nint": nint, "runs": in_range, "unlinked": unlinked,
            "prs": prs, "pr_error": pr_error}


def collect_prs(args, edges, required, pushes):
    try:
        listed = collect_list(gh_json(["pr", "list", "-R", args.repo, "--state", "merged", "--limit", "1000",
                                       "--json", "number,headRefName,headRefOid,mergedAt"]), "")
    except (RuntimeError, ValueError) as e:
        return [], "gh pr list 실패 — %s" % e
    prs = []
    for pr in listed:
        if not isinstance(pr, dict):
            continue
        branch = pr.get("headRefName") or ""
        merged = parse_iso(pr.get("mergedAt"))
        if not branch.startswith("seg/") or merged is None:
            continue
        i = interval_of(merged, edges)
        if i is None:
            continue
        run_id = branch[4:].rsplit("-", 1)[0]
        sha = pr.get("headRefOid") or ""
        rec = {"number": pr.get("number"), "interval": i, "M": merged,
               "P": None, "C": None, "push_fallback": False, "ci_fallback": False}
        times = [t for cmd, t in pushes.get(run_id, []) if branch in cmd and t <= merged]
        if times:
            rec["P"] = max(times)
        try:
            if rec["P"] is None and sha:
                suites = collect_list(gh_json(["api", "--paginate",
                                               "repos/%s/commits/%s/check-suites" % (args.repo, sha)]),
                                      "check_suites")
                created = [parse_iso(s.get("created_at")) for s in suites if isinstance(s, dict)]
                created = [c for c in created if c is not None]
                if created:
                    rec["P"] = min(created)
                    rec["push_fallback"] = True
            if sha:
                check_runs = collect_list(gh_json(["api", "--paginate",
                                                   "repos/%s/commits/%s/check-runs" % (args.repo, sha)]),
                                          "check_runs")
                done = [(c.get("name"), parse_iso(c.get("completed_at"))) for c in check_runs if isinstance(c, dict)]
                req = [t for n, t in done if n in required and t is not None]
                if req:
                    rec["C"] = max(req)
                else:
                    every = [t for n, t in done if t is not None]
                    if every:
                        rec["C"] = max(every)
                        rec["ci_fallback"] = True
        except (RuntimeError, ValueError) as e:
            sys.stderr.write("measure-check-push: gh api 실패 — PR #%s — %s\n" % (pr.get("number"), e))
        prs.append(rec)
    return prs, None


def duration(r):
    return (r["end"] - r["L"]).total_seconds() if r["end"] is not None else None


def classify(r):
    if r["keep"] is None:
        return "출력 없음"
    return "포화 위임" if r["keep"]["delegated"] else "로컬 끝까지"


def render(data, now):
    edges, nint, runs, prs = data["edges"], data["nint"], data["runs"], data["prs"]
    labels = []
    for i in range(nint):
        label = "%s ~ %s" % (fmt_iso(edges[i]), fmt_iso(edges[i + 1]))
        labels.append(label + (" (기준)" if i == 0 else ""))
    out = ["## check-push 재측정 (%s)" % fmt_iso(now), "", "구간: " + " · ".join(labels), ""]

    out += ["### 위임 여부별 소요와 통과 비율",
            "| 구간 | 구분 | 실행 수 | 소요 중앙값 / p90 | 통과 비율 | 종료 코드 4 |",
            "|---|---|---|---|---|---|"]
    for i in range(nint):
        part = [r for r in runs if r["interval"] == i]
        for cls in CLASSES:
            rows = part if cls == "전체" else [r for r in part if classify(r) == cls]
            durs = [duration(r) for r in rows if r["end"] is not None]
            num, den = pass_ratio(rows)
            linked = [r for r in rows if r["keep"] is not None]
            exit4 = str(sum(1 for r in linked if r["exit"] == 4)) if linked else NONE
            out.append("| %s | %s | %d | %s | %s | %s |" % (labels[i], cls, len(rows), fmt_med_p90(durs),
                                                             fmt_pct(num, den), exit4))
    out.append("")

    out += ["### 시작 시점 load1 구간별 통과 비율",
            "| 시작 시점 load1 | " + " | ".join(labels) + " |",
            "|---|" + "---|" * nint]
    for row in LOAD_ROWS:
        cells = []
        for i in range(nint):
            rows = [r for r in runs if r["interval"] == i and load_row(r["load"]) == row]
            if not rows:
                cells.append(NONE)
                continue
            num, den = pass_ratio(rows)
            durs = [duration(r) for r in rows if r["end"] is not None]
            cells.append("%s (%d건), 중앙값 %s" % (fmt_pct(num, den), len(rows), fmt_min(median(durs))))
        out.append("| %s | %s |" % (row, " | ".join(cells)))
    out.append("")

    out += ["### 호스트 큐 대기와 검사 시간",
            "| 구간 | 출력 있는 실행 | 큐 대기 중앙값 / p90 | 검사 시간 중앙값 / p90 |",
            "|---|---|---|---|"]
    for i in range(nint):
        linked = [r for r in runs if r["interval"] == i and r["keep"] is not None]
        waits = [max(0.0, (r["keep"]["S"] - r["L"]).total_seconds()) for r in linked]
        checks = [max(0.0, (r["end"] - r["keep"]["S"]).total_seconds()) for r in linked if r["end"] is not None]
        out.append("| %s | %d | %s | %s |" % (labels[i], len(linked), fmt_med_p90(waits), fmt_med_p90(checks)))
    out.append("")

    out += ["### 머지까지 걸린 시간",
            "| 구간 | PR 수 | push → 머지 중앙값 / p90 | 그중 CI 대기 중앙값 / p90 | push 시각 대체 | CI 끝 대체 |",
            "|---|---|---|---|---|---|"]
    for i in range(nint):
        part = [p for p in prs if p["interval"] == i]
        if data["pr_error"]:
            out.append("| %s | %s | %s | %s | %s | %s |" % (labels[i], NONE, NONE, NONE, NONE, NONE))
            continue
        merge = [(p["M"] - p["P"]).total_seconds() for p in part if p["P"] is not None]
        ci = [max(0.0, (p["C"] - p["P"]).total_seconds()) for p in part if p["P"] is not None and p["C"] is not None]
        out.append("| %s | %d | %s | %s | %d | %d |" % (
            labels[i], len(part), fmt_med_p90(merge), fmt_med_p90(ci),
            sum(1 for p in part if p["push_fallback"]), sum(1 for p in part if p["ci_fallback"])))
    out.append("")

    unfinished = sum(1 for r in runs if r["end"] is None)
    exit4 = sum(1 for r in runs if r["exit"] == 4)
    unknown = sum(1 for r in runs if r["load"] is None)
    out += ["### 세지 않은 것",
            "- 끝나지 않은 실행 %d건 · 종료 코드 4 %d건(통과 비율 분모에서 뺌) · 잇지 못한 보존 파일 %d개 · load1 미상 %d건"
            % (unfinished, exit4, data["unlinked"], unknown)]
    if data["pr_error"]:
        out.append("- PR 표를 채우지 못함: %s" % data["pr_error"])
    return "\n".join(out) + "\n"


def main(argv=None):
    p = argparse.ArgumentParser(description="Re-measure unattended check-push runs and push-to-merge time.")
    p.add_argument("--runs-root", required=True)
    p.add_argument("--keep-dir", required=True)
    p.add_argument("--repo", required=True)
    p.add_argument("--since", default=DEFAULT_SINCE)
    p.add_argument("--bound", action="append")
    p.add_argument("--until")
    p.add_argument("--required-checks", default=DEFAULT_REQUIRED)
    args = p.parse_args(argv)
    try:
        data = build(args)
    except ValueError as e:
        sys.stderr.write("measure-check-push: %s\n" % e)
        return 2
    if data["pr_error"]:
        sys.stderr.write("measure-check-push: %s\n" % data["pr_error"])
    sys.stdout.write(render(data, datetime.datetime.now(UTC)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
