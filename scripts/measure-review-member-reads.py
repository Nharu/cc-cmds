#!/usr/bin/env python3
"""Measure what the members of unattended reviews read and what that reading
writes to the prompt cache, beside the findings each review reported.

    measure-review-member-reads.py --runs-root DIR [--since YYYY-MM-DD] [--until YYYY-MM-DD]
                                   [--min-plugin-version X.Y.Z] [--max-plugin-version X.Y.Z]
                                   [--json [--out FILE]]

This is NOT a gate. Nothing here passes or fails a change; the output is a
measurement a person reads to compare the reviews of two plugin version
ranges. `make test` runs this script against synthetic fixtures only, never
against real run history.

What it reads, under `--runs-root` (REQUIRED, no default pointing at a real
home directory — a default would let the fixture test pass on a machine that
happens to hold run history):

  run directory    every directory directly under the root that holds both a
                   `ledger-path` file and a `log/` directory; any other entry
                   is skipped and counted. `started-at` (epoch seconds) gives
                   the run's UTC date for `--since` and `--until` (both
                   inclusive); `plugin/cc-cmds/.claude-plugin/plugin.json`
                   gives the plugin version for `--min-plugin-version` (that
                   version and above) and `--max-plugin-version` (below that
                   version, the version itself excluded). A run without a
                   readable value is skipped by the filters that need it.
  run ledger       the file `ledger-path` names. Its `- `stage-result`` rows
                   with `종류=review` are the reviews. A `- `cycle`` row gives
                   the report of the review before it.
  review log       `log/<스테이지>#<실행 버전>.json`, the review session's
                   stream (one JSON object per line).
  review report    the file the `cycle` row's `리포트 경로` names; a relative
                   path is taken from the repository that holds the ledger.

Reviews. A review is measured when its row reads `종단 부류=정상 완료`, its log
exists and the log holds member requests. The others are counted by the first
reason that holds: `정상 완료 아님`, `로그 없음`, `구성원 없음`.

Members. A member record carries the `parent_tool_use_id` of the lead's `Agent`
or `SendMessage` call; that call is one dispatch. The dispatch's role and round
come from the witness marker `<!-- cc-witness: <role> <round> complete` in the
call's input, and are `미상` when the input has none.

Figures per review, each printed as n (the reviews it covers), mean and median:

  cache_creation           `cache_creation_input_tokens` summed over the
                           members' message ids, each id once with the value of
                           its last record
  cache_creation_first     the same over each dispatch's first message id only
  cache_creation_per_dispatch   cache_creation / dispatches
  dispatches               dispatches that made at least one request
  cache_creation_round:R   the same as cache_creation over the dispatches of
                           round R; n counts the reviews that have that round
  chars_*                  characters of the members' tool results, by the call:
                           `code_read_whole` (a `Read` with neither `offset`
                           nor `limit`), `code_read_partial` (any other),
                           `bash`, `shared` (a `Read` under `/lead-read/`,
                           `/prompt/` or the run's plugin copy of the skills),
                           `witness` (a `Read` in a witness directory),
                           `saved_result` (a `Read` of a saved tool result)
                           and `other` (every other tool); `total` adds them
  overlap_*                characters of the lines of 25 or more characters in
                           the results of code `Read`, saved result `Read`,
                           `Bash` and `Grep` calls, line number prefix and
                           surrounding whitespace removed. A line is `first`
                           when no member received it before in the review,
                           else `same_dispatch` when this dispatch did, else
                           `same_role` when another dispatch of the same role
                           did, else `other_role`. A dispatch of unknown role
                           shares its role with no other.
  P0 P1 P2 P3, P0+P1       the counts of the report's `발견 요약` line. The
                           report is the one named by the first `cycle` row of
                           the same segment after the review's row and before
                           the segment's next review row. When the report
                           cannot be read or a count is not a number, P0 and P1
                           come from the `cycle` row and P2 and P3 are left
                           out; the number of such reviews is printed. A review
                           with no `cycle` row has no counts.

`report_differs` counts the reviews whose report and `cycle` row disagree on
P0 or P1: the report was written over by a later review, so its counts are not
that review's. Review counts by plugin version, by the `cycle` row's `모드` and
by member model are printed because a difference in them can move every figure.

Output. By default a table; `--json` prints one object holding `scope`,
`excluded`, `figures`, `findings`, `groups` and `reviews` (one entry per review,
in run name and ledger order), and `--out FILE` writes that object to FILE
instead of stdout. `--out` without `--json` is a usage error. A value that
cannot be computed is null in JSON and `-` in the table.

Exit codes: 0 when at least one run was read, 1 when none was (the table or
object is still printed), 2 for a usage error. It creates no file except the
one `--out` names.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import datetime  # noqa: E402
import hashlib  # noqa: E402
import json  # noqa: E402
import multiprocessing  # noqa: E402
import os  # noqa: E402
import re  # noqa: E402
import statistics  # noqa: E402
from collections import Counter, OrderedDict  # noqa: E402

PROG = "measure-review-member-reads.py"
PROCESSES = 4
MIN_LINE = 25
NORMAL_END = "정상 완료"
UNKNOWN = "미상"
DISPATCH_TOOLS = ("Agent", "SendMessage")
ROW_RE = re.compile(r"^- `(stage-result|cycle)` \| ")
# A placeholder in braces is the marker's template, not a dispatch's own marker.
WITNESS_RE = re.compile(r"<!-- cc-witness: ([^\s{}]+) ([^\s{}]+) complete")
LINE_NUMBER_RE = re.compile(r"^\s*\d+[\t→:-]")
SUMMARY_PREFIX = "- **발견 요약**:"
SUMMARY_RE = re.compile(r"\bP([0-3])\s+(\d+)건")
NOT_NORMAL, NO_LOG, NO_MEMBER = "정상 완료 아님", "로그 없음", "구성원 없음"
CHARS = ["code_read_whole", "code_read_partial", "bash", "shared", "witness",
         "saved_result", "other"]
OVERLAPS = ["first", "same_dispatch", "same_role", "other_role"]
SEVERITIES = ["P0", "P1", "P2", "P3"]


def date_arg(s):
    try:
        return datetime.datetime.strptime(s, "%Y-%m-%d").date()
    except ValueError:
        raise argparse.ArgumentTypeError("expected YYYY-MM-DD, got %r" % s)


def version_tuple(s):
    if not isinstance(s, str) or not re.match(r"^\d+\.\d+\.\d+$", s):
        return None
    return tuple(int(x) for x in s.split("."))


def version_arg(s):
    v = version_tuple(s)
    if v is None:
        raise argparse.ArgumentTypeError("expected X.Y.Z, got %r" % s)
    return v


def version_text(v):
    return ".".join(map(str, v)) if v else UNKNOWN


def read_file(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return None


def run_date(run):
    s = (read_file(os.path.join(run, "started-at")) or "").strip()
    if not s.isdigit():
        return None
    return datetime.datetime.fromtimestamp(int(s), datetime.timezone.utc).date()


def plugin_version(run):
    s = read_file(os.path.join(run, "plugin", "cc-cmds", ".claude-plugin", "plugin.json"))
    try:
        return version_tuple(json.loads(s).get("version")) if s else None
    except (ValueError, AttributeError):
        return None


def ledger_rows(text):
    """[(series, fields)] of the `stage-result` and `cycle` rows, in order."""
    out = []
    for line in text.splitlines():
        m = ROW_RE.match(line)
        if not m:
            continue
        fields = {}
        for p in line.split(" | ")[1:]:
            if "=" in p:
                k, v = p.split("=", 1)
                fields[k.strip()] = v.strip()
        out.append((m.group(1), fields))
    return out


def cycle_after(rows, i):
    """The first `cycle` row of the segment of review row `i` that comes after
    it and before the segment's next review row, or None."""
    segment = rows[i][1].get("세그먼트")
    for series, fields in rows[i + 1:]:
        if fields.get("세그먼트") != segment:
            continue
        if series == "cycle":
            return fields
        if fields.get("종류") == "review":
            return None
    return None


def count(s):
    return int(s) if isinstance(s, str) and s.isdigit() else None


def repo_root(path):
    """The nearest directory above `path` holding `.git`, else its directory."""
    start = d = os.path.dirname(os.path.abspath(path))
    while True:
        if os.path.exists(os.path.join(d, ".git")):
            return d
        up = os.path.dirname(d)
        if up == d:
            return start
        d = up


def report_counts(path):
    """{severity: count} of the report's summary line, or None when the report
    or any of the four counts is missing."""
    for line in (read_file(path) or "").splitlines():
        if line.startswith(SUMMARY_PREFIX):
            found = {"P" + s: int(n) for s, n in SUMMARY_RE.findall(line)}
            return found if len(found) == len(SEVERITIES) else None
    return None


def findings(cycle, ledger):
    """(severity -> count or None, source, whether report and row disagree)."""
    counts = dict.fromkeys(SEVERITIES)
    if cycle is None:
        return counts, "없음", False
    row = {s: count(cycle.get(s)) for s in ("P0", "P1")}
    path = (cycle.get("리포트 경로") or "").strip("`")
    if path and not os.path.isabs(path):
        path = os.path.join(repo_root(ledger), path)
    report = report_counts(path) if path else None
    if report is None:
        counts.update(row)
        return counts, "cycle 행", False
    differs = any(row[s] is not None and row[s] != report[s] for s in row)
    return report, "리포트", differs


def result_text(content):
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text") or "" for b in content or []
                     if isinstance(b, dict) and b.get("type") == "text")


def classify(name, inp):
    """The `chars_*` class of a member's call."""
    if name == "Bash":
        return "bash"
    if name != "Read":
        return "other"
    path = str(inp.get("file_path") or "")
    if "/lead-read/" in path or "/prompt/" in path or "/plugin/cc-cmds/skills/" in path:
        return "shared"
    if "cc-team-witness" in path:
        return "witness"
    if "/tool-results/" in path:
        return "saved_result"
    whole = inp.get("offset") is None and inp.get("limit") is None
    return "code_read_whole" if whole else "code_read_partial"


def line_key(line):
    return hashlib.blake2b(line.encode("utf-8", "replace"), digest_size=8).digest()


def add_overlap(text, dispatch, role, seen, overlap):
    for line in text.split("\n"):
        line = LINE_NUMBER_RE.sub("", line).strip()
        if len(line) < MIN_LINE:
            continue
        holders = seen.setdefault(line_key(line), {})
        if not holders:
            cls = "first"
        elif dispatch in holders:
            cls = "same_dispatch"
        elif role is not None and role in holders.values():
            cls = "same_role"
        else:
            cls = "other_role"
        overlap[cls] += len(line)
        holders[dispatch] = role


def parse_log(path):
    """The member figures of one review log, or None when it has no member
    request."""
    roles, calls, done, seen = {}, {}, set(), {}
    usage = OrderedDict()
    chars, overlap, models = Counter(), Counter(), set()
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            try:
                o = json.loads(raw)
            except ValueError:
                continue
            if not isinstance(o, dict):
                continue
            msg = o.get("message") if isinstance(o.get("message"), dict) else {}
            blocks = msg.get("content") if isinstance(msg.get("content"), list) else []
            blocks = [b for b in blocks if isinstance(b, dict)]
            parent = o.get("parent_tool_use_id")
            if not parent:
                for b in blocks:
                    if b.get("type") == "tool_use" and b.get("name") in DISPATCH_TOOLS:
                        m = WITNESS_RE.search(json.dumps(b.get("input"), ensure_ascii=False))
                        roles[b.get("id")] = m.groups() if m else (None, UNKNOWN)
                continue
            if o.get("type") == "assistant":
                if msg.get("id"):
                    written = (msg.get("usage") or {}).get("cache_creation_input_tokens")
                    usage.setdefault(parent, OrderedDict())[msg["id"]] = written or 0
                if msg.get("model"):
                    models.add(msg["model"])
                for b in blocks:
                    if b.get("type") == "tool_use":
                        inp = b.get("input") if isinstance(b.get("input"), dict) else {}
                        calls[b.get("id")] = (b.get("name"), inp)
            elif o.get("type") == "user":
                for b in blocks:
                    cid = b.get("tool_use_id")
                    if b.get("type") != "tool_result" or cid in done:
                        continue
                    done.add(cid)
                    name, inp = calls.get(cid, (None, {}))
                    text = result_text(b.get("content"))
                    cls = classify(name, inp)
                    chars[cls] += len(text)
                    if cls in ("code_read_whole", "code_read_partial", "saved_result", "bash") \
                            or name == "Grep":
                        add_overlap(text, parent, roles.get(parent, (None, UNKNOWN))[0], seen, overlap)
    if not usage:
        return None
    rounds = Counter()
    for parent, ids in usage.items():
        rounds[roles.get(parent, (None, UNKNOWN))[1]] += sum(ids.values())
    total = sum(rounds.values())
    figures = OrderedDict([
        ("cache_creation", total),
        ("cache_creation_first", sum(next(iter(ids.values())) for ids in usage.values())),
        ("cache_creation_per_dispatch", total / len(usage)),
        ("dispatches", len(usage))])
    for r in sorted(rounds):
        figures["cache_creation_round:" + r] = rounds[r]
    figures["chars_total"] = sum(chars.values())
    for c in CHARS:
        figures["chars_" + c] = chars[c]
    for c in OVERLAPS:
        figures["overlap_" + c] = overlap[c]
    return {"models": sorted(models), "figures": figures}


def select_runs(args):
    """(run directories kept, entries that are no run, runs left out)."""
    kept, other, filtered = [], 0, 0
    for name in sorted(os.listdir(args.runs_root)):
        run = os.path.join(args.runs_root, name)
        if not (os.path.isfile(os.path.join(run, "ledger-path"))
                and os.path.isdir(os.path.join(run, "log"))):
            other += 1
            continue
        day, version = run_date(run), plugin_version(run)
        if ((args.since and (day is None or day < args.since))
                or (args.until and (day is None or day > args.until))
                or (args.min_plugin_version and (version is None or version < args.min_plugin_version))
                or (args.max_plugin_version and (version is None or version >= args.max_plugin_version))):
            filtered += 1
            continue
        kept.append((name, run, version))
    return kept, other, filtered


def collect_reviews(runs, excluded):
    """The reviews whose log exists, and how many kept runs had no readable
    ledger. Adds the others to `excluded`."""
    reviews, no_ledger = [], 0
    for name, run, version in runs:
        ledger = (read_file(os.path.join(run, "ledger-path")) or "").strip()
        text = read_file(ledger) if ledger else None
        if text is None:
            no_ledger += 1
            continue
        rows = ledger_rows(text)
        for i, (series, fields) in enumerate(rows):
            if series != "stage-result" or fields.get("종류") != "review":
                continue
            if fields.get("종단 부류") != NORMAL_END:
                excluded[NOT_NORMAL] += 1
                continue
            log_name = "%s#%s" % (fields.get("스테이지"), fields.get("실행 버전"))
            log = os.path.join(run, "log", log_name + ".json")
            if not os.path.isfile(log):
                excluded[NO_LOG] += 1
                continue
            cycle = cycle_after(rows, i)
            counts, source, differs = findings(cycle, ledger)
            reviews.append({"id": "%s/%s" % (name, log_name), "log": log,
                            "version": version_text(version),
                            "mode": (cycle or {}).get("모드") or UNKNOWN,
                            "findings": counts, "findings_source": source,
                            "report_differs": differs})
    return reviews, no_ledger


def summarize(values):
    """n, mean and median of the values that are not None."""
    values = [v for v in values if v is not None]
    return OrderedDict([("n", len(values)),
                        ("mean", sum(values) / len(values) if values else None),
                        ("median", statistics.median(values) if values else None)])


def measure(args):
    runs, other, filtered = select_runs(args)
    excluded = OrderedDict((k, 0) for k in (NOT_NORMAL, NO_LOG, NO_MEMBER))
    candidates, no_ledger = collect_reviews(runs, excluded)
    parsed = []
    if candidates:
        with multiprocessing.Pool(min(PROCESSES, len(candidates))) as pool:
            parsed = pool.map(parse_log, [r["log"] for r in candidates], 1)
    reviews = []
    for r, p in zip(candidates, parsed):
        if p is None:
            excluded[NO_MEMBER] += 1
            continue
        reviews.append(OrderedDict([
            ("id", r["id"]), ("version", r["version"]), ("mode", r["mode"]),
            ("models", p["models"]), ("figures", p["figures"]), ("findings", r["findings"]),
            ("findings_source", r["findings_source"]), ("report_differs", r["report_differs"])]))

    names = ["cache_creation", "cache_creation_first", "cache_creation_per_dispatch", "dispatches"]
    names += sorted({f for r in reviews for f in r["figures"]
                     if f.startswith("cache_creation_round:")})
    names += ["chars_total"] + ["chars_" + c for c in CHARS] + ["overlap_" + c for c in OVERLAPS]
    figures = OrderedDict((f, summarize([r["figures"].get(f) for r in reviews])) for f in names)
    for s in SEVERITIES:
        figures[s] = summarize([r["findings"][s] for r in reviews])
    figures["P0+P1"] = summarize([
        None if r["findings"]["P0"] is None or r["findings"]["P1"] is None
        else r["findings"]["P0"] + r["findings"]["P1"] for r in reviews])

    sources = Counter(r["findings_source"] for r in reviews)
    groups = OrderedDict([
        ("version", Counter(r["version"] for r in reviews)),
        ("mode", Counter(r["mode"] for r in reviews)),
        ("model", Counter(", ".join(r["models"]) or UNKNOWN for r in reviews))])
    return OrderedDict([
        ("scope", OrderedDict([
            ("runs_root", args.runs_root),
            ("since", args.since.isoformat() if args.since else None),
            ("until", args.until.isoformat() if args.until else None),
            ("min_plugin_version",
             version_text(args.min_plugin_version) if args.min_plugin_version else None),
            ("max_plugin_version",
             version_text(args.max_plugin_version) if args.max_plugin_version else None),
            ("runs", len(runs)), ("skipped_not_run", other), ("skipped_filter", filtered),
            ("runs_without_ledger", no_ledger), ("reviews", len(reviews))])),
        ("excluded", excluded),
        ("figures", figures),
        ("findings", OrderedDict([
            ("from_report", sources["리포트"]), ("from_cycle_row", sources["cycle 행"]),
            ("without_cycle_row", sources["없음"]),
            ("report_differs", sum(r["report_differs"] for r in reviews))])),
        ("groups", OrderedDict((k, OrderedDict(sorted(c.items()))) for k, c in groups.items())),
        ("reviews", reviews)])


def fmt(v):
    if v is None:
        return "-"
    if isinstance(v, float):
        return "{:,.1f}".format(v)
    return "{:,}".format(v)


def render_table(doc):
    s, f = doc["scope"], doc["findings"]
    lines = [
        "measure-review-member-reads: %s · since %s · until %s · 버전 %s 이상 %s 미만" % (
            s["runs_root"], s["since"] or "-", s["until"] or "-",
            s["min_plugin_version"] or "-", s["max_plugin_version"] or "-"),
        "런 %d · 거른 런 %d · 런이 아닌 항목 %d · 원장을 읽지 못한 런 %d · 리뷰 %d · 뺀 리뷰: %s" % (
            s["runs"], s["skipped_filter"], s["skipped_not_run"], s["runs_without_ledger"],
            s["reviews"], " · ".join("%s %d" % kv for kv in doc["excluded"].items())),
        "",
        "figure | n | mean | median",
        "--- | --- | --- | ---"]
    for name, v in doc["figures"].items():
        lines.append(" | ".join([name, fmt(v["n"]), fmt(v["mean"]), fmt(v["median"])]))
    lines += [
        "",
        "발견 수: 리포트에서 %d · P2·P3 을 뺀 리뷰(cycle 행에서) %d · cycle 행 없음 %d · "
        "리포트와 cycle 행의 P0·P1 이 다른 리뷰 %d" % (
            f["from_report"], f["from_cycle_row"], f["without_cycle_row"], f["report_differs"])]
    for label, key in (("플러그인 버전", "version"), ("모드", "mode"), ("구성원 모델", "model")):
        lines.append("%s별 리뷰 수: %s" % (
            label, " · ".join("%s %d" % kv for kv in doc["groups"][key].items()) or "-"))
    return "\n".join(lines)


def main(argv=None):
    ap = argparse.ArgumentParser(prog=PROG, allow_abbrev=False,
                                 description="Measure what members of unattended reviews read.")
    ap.add_argument("--runs-root", required=True)
    ap.add_argument("--since", type=date_arg)
    ap.add_argument("--until", type=date_arg)
    ap.add_argument("--min-plugin-version", type=version_arg)
    ap.add_argument("--max-plugin-version", type=version_arg)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--out", metavar="FILE")
    args = ap.parse_args(argv)
    if args.out is not None and not args.json:
        ap.error("--out needs --json")
    if not os.path.isdir(args.runs_root):
        ap.error("not a directory: %s" % args.runs_root)

    doc = measure(args)
    text = json.dumps(doc, ensure_ascii=False, indent=2) if args.json else render_table(doc)
    if args.out is not None:
        try:
            with open(args.out, "w", encoding="utf-8") as f:
                f.write(text + "\n")
        except OSError as e:
            sys.stderr.write("%s: error: cannot write %s: %s\n" % (PROG, args.out, e))
            return 2
    else:
        print(text)
    return 0 if doc["scope"]["runs"] else 1


if __name__ == "__main__":
    sys.exit(main())
