#!/usr/bin/env python3
"""Replay recorded `make check-push` runs under the current rule for leaving
derived goals to CI, and compare the modelled time with what each run did.

    replay-check-push-derive.py [--records DIR] [--timing FILE]
                                [--since ISO] [--until ISO]
                                [--min-derived N] [--max-ratio R]
                                [--max-median-local N] [--min-records N]

Read-only: it reads the stamps check-push left, the gate timing record, the
repository's objects and the tree of the current directory, and writes to
stdout only.

Records. Every stamp in `--records` (default `cc-cmds-check-push` under the
common git directory) that holds a `유도목표=` line and whose `at=` lies in
`--since` .. `--until`, both ends included. A record whose `commit=` or `base=`
is not a commit of this repository (`base=없음` included), or whose time or
merge base cannot be read, is left out with a line `제외 <at> <commit> <why>`.
The change of a record is `git diff --name-only --no-renames` from the merge
base of its base and commit to the commit.

The two rules. The goals that ran locally under the old rule are the record's
`유도목표=` without its `CI몫=`: what the run did. Under the current rule a
derived goal stays local when any of these holds, judged as
check_push_ci_defers of scripts/check-push.sh does:

  run/ 아님         it is not a run/ goal
  엔트리 스크립트   the change holds its entry script
  직접 대상         scripts/check-push-ci.tsv has a row for it and the change
                    holds one of the row's direct targets or that file itself;
                    every goal when the file cannot be read
  macOS 확인        it is a suite of `make print-darwin-narrow-suites` and no
                    changed path matches the notify-macos rows of
                    scripts/ci-paths.tsv; every goal when the list cannot be
                    had
  lint 경로         no changed path matches the lint rows of that file; every
                    goal when it cannot be read

These inputs come from the current tree, not from the record's commit, whose
tree may be older than the files themselves. A stamp does not hold the goals
the run named, so both rules take none as named.

The model. A key of the timing record (default `cc-cmds-gate-timing.tsv` under
the common git directory) costs the median of its rows; a goal is the key
`make:<goal>`. A goal with no row costs the round(0.9 * (n - 1))-th of the
sorted goal medians, a section the same of the section medians. The local
derived goals and the record's `sections=` go longest first into `병렬=` slots
(4 without the field), each to the slot that is free first, and the last slot
to end gives the time. It leaves out slot waits and host contention, so only
the ratio of the two rules means anything.

The verdict looks at the records with at least `--min-derived` derived goals.
With fewer than `--min-records` of them it is 판정불가; otherwise it is 통과
when the p90 (the ceil(0.9 n)-th sorted value) of the current rule is at most
`--max-ratio` times the old one and the median of its local derived goals is
at most `--max-median-local`, else 실패. `무인 표시 없음 n=` counts the
records without a `포화=` line, which only an unattended run writes; it changes
neither the records nor the verdict.

Exit codes: 0 통과, 1 실패, 2 판정불가 or a usage error.
"""
import sys

sys.dont_write_bytecode = True

import argparse  # noqa: E402
import datetime  # noqa: E402
import fnmatch  # noqa: E402
import heapq  # noqa: E402
import os  # noqa: E402
import statistics  # noqa: E402
import subprocess  # noqa: E402

CI_LIST = "scripts/check-push-ci.tsv"
CI_PATHS = "scripts/ci-paths.tsv"
NONE = "없음"
EMPTY_VALUES = ("", NONE, "판정불가", "꺼짐")
DEFAULT_GOAL_COST = 600.0
DEFAULT_SECTION_COST = 60.0


def run(args, cwd=None, env=None):
    """stdout of a command, or None when it failed."""
    try:
        out = subprocess.run(args, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False)
    except OSError:
        return None
    if out.returncode != 0:
        return None
    return out.stdout.decode("utf-8", "replace")


def parse_iso(text):
    try:
        t = datetime.datetime.strptime(text or "", "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        return None
    return t


def items(value):
    """The comma list of a stamp field."""
    if value is None or value in EMPTY_VALUES:
        return []
    return [x for x in value.split(",") if x]


# ---- inputs -----------------------------------------------------------------

def read_stamp(path):
    fields = {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            key, sep, value = line.rstrip("\n").partition("=")
            if sep:
                fields.setdefault(key, value)
    return fields


def read_records(directory):
    records = []
    for name in sorted(os.listdir(directory)):
        path = os.path.join(directory, name)
        if name.startswith(".") or not os.path.isfile(path):
            continue
        fields = read_stamp(path)
        if "유도목표" in fields:
            records.append(fields)
    records.sort(key=lambda d: (d.get("at", ""), d.get("commit", "")))
    return records


class Costs(object):
    """Seconds per goal and section, the medians of the timing record."""

    def __init__(self, path):
        rows = {}
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if len(parts) < 3:
                    continue
                try:
                    rows.setdefault(parts[0], []).append(float(parts[1]))
                except ValueError:
                    continue
        self.median = dict((k, statistics.median(v)) for k, v in rows.items())
        goals = sorted(v for k, v in self.median.items() if k.startswith("make:"))
        sections = sorted(v for k, v in self.median.items() if not k.startswith("make:"))
        self.untimed_goal = self.untimed(goals, DEFAULT_GOAL_COST)
        self.untimed_section = self.untimed(sections, DEFAULT_SECTION_COST)

    @staticmethod
    def untimed(medians, default):
        return medians[int(round(0.9 * (len(medians) - 1)))] if medians else default

    def goal(self, goal):
        return self.median.get("make:" + goal, self.untimed_goal)

    def section(self, section):
        return self.median.get(section, self.untimed_section)


def read_ci_list(root):
    """Goal -> direct targets, or None when the list cannot be read."""
    rows = {}
    try:
        with open(os.path.join(root, CI_LIST), encoding="utf-8") as f:
            for line in f:
                line = line.rstrip("\n")
                if not line.strip() or line.startswith("#"):
                    continue
                goal, _, targets = line.partition("\t")
                rows.setdefault(goal, []).extend(targets.split())
    except (OSError, UnicodeDecodeError):
        return None
    return rows


def read_ci_paths(root):
    """Workflow -> path patterns; empty when the file cannot be read."""
    rows = {}
    try:
        with open(os.path.join(root, CI_PATHS), encoding="utf-8") as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if len(parts) == 3 and parts[0] == "경로":
                    rows.setdefault(parts[1], []).append(parts[2])
    except (OSError, UnicodeDecodeError):
        return {}
    return rows


def read_narrow_suites(root):
    """The run/ goals the macOS workflow also runs, or None when unknown."""
    env = dict((k, v) for k, v in os.environ.items() if k not in ("MAKEFLAGS", "MFLAGS", "MAKELEVEL"))
    out = run(["make", "-s", "--no-print-directory", "print-darwin-narrow-suites"], cwd=root, env=env)
    suites = [x for x in (out or "").splitlines() if x.strip()]
    return set("run/" + x for x in suites) if suites else None


# ---- the current rule -------------------------------------------------------

def path_matches(path, pattern):
    if pattern.endswith("/**"):
        return path.startswith(pattern[:-2])
    return fnmatch.fnmatchcase(path, pattern) and path.count("/") == pattern.count("/")


def target_changed(target, changed):
    if target.endswith("/"):
        return any(p.startswith(target) for p in changed)
    return target in changed


class Rule(object):
    def __init__(self, root):
        self.ci_list = read_ci_list(root)
        self.ci_paths = read_ci_paths(root)
        self.narrow = read_narrow_suites(root)

    def covers(self, workflow, changed):
        return any(path_matches(p, pat) for p in changed for pat in self.ci_paths.get(workflow, []))

    def local_goals(self, derived, changed):
        """[(goal, reason)] of the derived goals this rule keeps local."""
        lint = self.covers("lint", changed)
        mac = self.covers("notify-macos", changed)
        kept = []
        for goal in derived:
            why = self.reason(goal, changed, lint, mac)
            if why:
                kept.append((goal, why))
        return kept

    def reason(self, goal, changed, lint, mac):
        if not goal.startswith("run/") or goal == "run/":
            return "run/ 아님"
        if goal[len("run/"):] in changed:
            return "엔트리 스크립트"
        if self.ci_list is None:
            return "직접 대상"
        if goal in self.ci_list and any(target_changed(t, changed) for t in [CI_LIST] + self.ci_list[goal]):
            return "직접 대상"
        if self.narrow is None or (goal in self.narrow and not mac):
            return "macOS 확인"
        if not lint:
            return "lint 경로"
        return None


# ---- the model --------------------------------------------------------------

def makespan(jobs, slots):
    ends = [0.0] * max(1, slots)
    for job in sorted(jobs, reverse=True):
        heapq.heappush(ends, heapq.heappop(ends) + job)
    return max(ends)


def p90(values):
    ordered = sorted(values)
    return ordered[(9 * len(ordered) + 9) // 10 - 1]


def changed_paths(base, commit):
    """(paths, None), or (None, why) when the change cannot be had."""
    for name, value in (("commit", commit), ("base", base)):
        if value in EMPTY_VALUES or value.startswith("-") \
                or run(["git", "cat-file", "-e", value + "^{commit}"]) is None:
            return None, "%s=%s 객체가 없다" % (name, value or NONE)
    merge_base = run(["git", "merge-base", base, commit])
    if not merge_base:
        return None, "merge-base 를 얻지 못했다"
    out = run(["git", "-c", "core.quotePath=false", "diff", "--name-only", "--no-renames", merge_base.strip(), commit])
    if out is None:
        return None, "변경 집합을 얻지 못했다"
    return set(x for x in out.split("\n") if x), None


def replay(record, rule, costs):
    """The figures of one record, or the reason it is left out."""
    changed, why = changed_paths(record.get("base", ""), record.get("commit", ""))
    if changed is None:
        return None, why
    derived = items(record.get("유도목표"))
    left = set(items(record.get("CI몫")))
    old = [g for g in derived if g not in left]
    kept = rule.local_goals(derived, changed)
    parallel = record.get("병렬", "")
    slots = int(parallel) if parallel.isascii() and parallel.isdigit() else 4
    sections = [costs.section(s) for s in items(record.get("sections"))]
    return {
        "derived": len(derived),
        "old": len(old),
        "new": len(kept),
        "kept": kept,
        "old_time": makespan([costs.goal(g) for g in old] + sections, slots),
        "new_time": makespan([costs.goal(g) for g, _ in kept] + sections, slots),
        "marked": "포화" in record,
    }, None


def build(args):
    root = run(["git", "rev-parse", "--show-toplevel"])
    common = run(["git", "rev-parse", "--git-common-dir"])
    if root is None or common is None:
        raise ValueError("git 저장소 안에서 돌린다")
    root, common = root.rstrip("\n"), os.path.abspath(common.rstrip("\n"))
    bounds = {}
    for name in ("since", "until"):
        text = getattr(args, name)
        bounds[name] = parse_iso(text) if text else None
        if text and bounds[name] is None:
            raise ValueError("--%s 를 YYYY-mm-ddTHH:MM:SSZ 로 읽지 못했다 — %s" % (name, text))
    directory = args.records or os.path.join(common, "cc-cmds-check-push")
    timing = args.timing or os.path.join(common, "cc-cmds-gate-timing.tsv")
    try:
        records = read_records(directory)
    except OSError as e:
        raise ValueError("--records 를 읽지 못했다 — %s" % e)
    try:
        costs = Costs(timing)
    except OSError as e:
        raise ValueError("--timing 을 읽지 못했다 — %s" % e)
    rule = Rule(root)

    lines, kept = [], []
    for record in records:
        at, commit = record.get("at", ""), record.get("commit", "")
        when = parse_iso(at)
        if when is None:
            lines.append("제외 %s %s at= 을 읽지 못했다" % (at or NONE, commit or NONE))
            continue
        if (bounds["since"] and when < bounds["since"]) or (bounds["until"] and when > bounds["until"]):
            continue
        result, why = replay(record, rule, costs)
        if result is None:
            lines.append("제외 %s %s %s" % (at, commit or NONE, why))
            continue
        kept.append(result)
        lines.append("기록 %s %s 유도=%d 옛로컬=%d 새로컬=%d 옛모델초=%.0f 새모델초=%.0f 새로컬목표=%s" % (
            at, commit, result["derived"], result["old"], result["new"], result["old_time"], result["new_time"],
            ",".join("%s(%s)" % pair for pair in result["kept"]) or NONE))
    return lines, kept


def judge(args, lines, kept):
    """Adds the summary lines and returns the exit code."""
    big = [r for r in kept if r["derived"] >= args.min_derived]
    old = p90([r["old_time"] for r in big]) if big else None
    new = p90([r["new_time"] for r in big]) if big else None
    median = statistics.median([r["new"] for r in big]) if big else None
    ratio = new / old if old else None
    if len(big) < args.min_records or ratio is None:
        verdict, code = "판정불가", 2
    elif ratio <= args.max_ratio and median <= args.max_median_local:
        verdict, code = "통과", 0
    else:
        verdict, code = "실패", 1
    lines += [
        "대상 기록 n=%d" % len(kept),
        "유도>=%d n=%d" % (args.min_derived, len(big)),
        "옛 모델 p90 분=%s" % (NONE if old is None else "%.1f" % (old / 60.0)),
        "새 모델 p90 분=%s" % (NONE if new is None else "%.1f" % (new / 60.0)),
        "비=%s" % (NONE if ratio is None else "%.3f" % ratio),
        "새 로컬 유도 중앙값=%s" % (NONE if median is None else "%g" % median),
        "무인 표시 없음 n=%d" % sum(1 for r in kept if not r["marked"]),
        "판정: %s" % verdict,
    ]
    return code


def main(argv=None):
    p = argparse.ArgumentParser(description="Replay check-push records under the current rule for derived goals.")
    p.add_argument("--records")
    p.add_argument("--timing")
    p.add_argument("--since")
    p.add_argument("--until")
    p.add_argument("--min-derived", type=int, default=70)
    p.add_argument("--max-ratio", type=float, default=0.85)
    p.add_argument("--max-median-local", type=float, default=30)
    p.add_argument("--min-records", type=int, default=10)
    args = p.parse_args(argv)
    try:
        lines, kept = build(args)
    except ValueError as e:
        sys.stderr.write("replay-check-push-derive: %s\n" % e)
        return 2
    code = judge(args, lines, kept)
    sys.stdout.write("\n".join(lines) + "\n")
    return code


if __name__ == "__main__":
    sys.exit(main())
