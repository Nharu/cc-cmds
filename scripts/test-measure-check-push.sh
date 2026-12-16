#!/usr/bin/env bash
# Test scripts/measure-check-push.py against a synthetic runs root, keep
# directory and `gh` double built under a mktemp directory.
#
# Nothing here reads a real home directory or calls GitHub: the script takes
# every root as a required argument, and a `gh` stub at the front of PATH
# answers from fixture files. Every expected value is counted by hand from the
# runs the generator writes; the comments beside each run give the figures.
#
# Usage: bash scripts/test-measure-check-push.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
measure="$script_dir/measure-check-push.py"

failures=0
passed=0

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 — got '$2', want '$3'"; fi; }
has_line() {
  if grep -qxF -- "$2" "$tmp/out.md"; then pass "$1"; else fail "$1 — missing line: $2"; fi
}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-measure-check-push.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# ---- fixture generator -------------------------------------------------------

cat > "$tmp/gen.py" <<'PY'
import datetime, json, os, sys

base = sys.argv[1]
root = os.path.join(base, "runs")
keep = os.path.join(base, "keep")
fix = os.path.join(base, "gh")
for d in (root, keep, fix):
    os.makedirs(d)
UTC = datetime.timezone.utc


def t(s):
    return datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%S").replace(tzinfo=UTC)


def iso(x):
    return x.strftime("%Y-%m-%dT%H:%M:%S.%f")[:-3] + "Z"


SEC = datetime.timedelta(seconds=1)
logs = {}
n = [0]


def log(run, name):
    return logs.setdefault((run, name), [])


def bash_use(lines, cmd, at, background):
    n[0] += 1
    uid = "toolu_%04d" % n[0]
    inp = {"command": cmd, "description": "d"}
    if background:
        inp["run_in_background"] = True
    lines.append({"type": "assistant", "message": {"id": "msg_%d" % n[0], "role": "assistant", "content": [
        {"type": "tool_use", "id": uid, "name": "Bash", "input": inp}]}, "written_at": iso(at)})
    return uid


def bg(run, name, cmd, L, end=None, status=None, mode="updated", background=True):
    lines = log(run, name)
    uid = bash_use(lines, cmd, L - SEC, background)
    tid = "task_%s" % uid
    lines.append({"type": "system", "subtype": "task_started", "task_id": tid, "tool_use_id": uid,
                  "is_backgrounded": background, "written_at": iso(L)})
    if end is None:
        return
    if mode == "updated":
        lines.append({"type": "system", "subtype": "task_updated", "task_id": tid,
                      "patch": {"status": status, "end_time": int(end.timestamp() * 1000)},
                      "written_at": iso(end + SEC)})
        # A notification written later must not move E.
        lines.append({"type": "system", "subtype": "task_notification", "task_id": tid, "tool_use_id": uid,
                      "status": status, "output_file": "/x/tasks/%s.output" % tid,
                      "written_at": iso(end + 5 * SEC)})
    else:
        lines.append({"type": "system", "subtype": "task_notification", "task_id": tid, "tool_use_id": uid,
                      "status": status, "output_file": "/x/tasks/%s.output" % tid, "written_at": iso(end)})


def push(run, name, branch, result_at, is_error=False):
    lines = log(run, name)
    cmd = ("/x/orchestrator/gate.sh exec --manifest \"$CC_PIPELINE_MANIFEST\" --cutpoint push "
           "--reach 협업 --rationale 'p' -- git push origin " + branch)
    uid = bash_use(lines, cmd, result_at - 2 * SEC, False)
    lines.append({"type": "user", "message": {"role": "user", "content": [
        {"tool_use_id": uid, "type": "tool_result", "content": "ok", "is_error": is_error}]},
        "written_at": iso(result_at)})


def host_load(run, samples):
    d = os.path.join(root, run)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "host-load.jsonl"), "w") as f:
        for at, load in samples:
            f.write(json.dumps({"schema": 1, "at": at, "load1": load, "ncpu": 12}) + "\n")


def kept(name, start, run, stage, verb, body, code):
    lines = ["# cc-check-push-out v1", "시작=" + start, "런=" + run, "스테이지=" + stage, "동사=" + verb,
             "워크트리=/w", "# 출력"] + body
    if code is not None:
        lines += ["# 끝", "끝=2026-12-31T00:00:00Z", "종료코드=%d" % code]
    with open(os.path.join(keep, name), "w") as f:
        f.write("\n".join(lines) + "\n")


CP = "make check-push CHECK_PUSH_GOALS=run/scripts/x.sh"
WRAP = "/x/hostq/hostq.sh run --kind 무인 -- bash -c 'git fetch --no-tags origin && make check-push'"
DELEG = "check-push: CI 몫(포화) — run/scripts/x.sh (포화)"

# R0: its name dates it more than a day before --since, so it is skipped whole.
bg("20261202-old0", "A#1.json", CP, t("2026-12-05T11:00:00"), t("2026-12-05T11:10:00"), "completed")

# R1 (baseline interval). No kept output exists for it.
R1 = "20261205-aaaa"
# a: 30 min, pass, load 26.9 (< 27); end from the notification only.
bg(R1, "A#1.json", CP, t("2026-12-05T10:00:00"), t("2026-12-05T10:30:00"), "completed", mode="notify")
# b: last second of the baseline, 20 min, failure, load 27 sampled exactly 180 s before.
bg(R1, "A#2.json", WRAP, t("2026-12-10T21:35:59"), t("2026-12-10T21:55:59"), "failed")
# Not runs: a foreground check-push, a background check-push-verify and
# check-items, and a background check-push in a routing-shift log.
bg(R1, "A#1.json", CP, t("2026-12-06T10:00:00"), t("2026-12-06T10:30:00"), "completed", background=False)
bg(R1, "A#1.json", "make check-push-verify", t("2026-12-06T11:00:00"), t("2026-12-06T11:01:00"), "completed")
bg(R1, "A#1.json", "make check-items CHECK_PUSH_GOALS=x", t("2026-12-06T12:00:00"), t("2026-12-06T12:30:00"), "completed")
bg(R1, "shift-1.json", CP, t("2026-12-06T13:00:00"), t("2026-12-06T13:30:00"), "completed")
host_load(R1, [("2026-12-05T09:59:00Z", 26.9), ("2026-12-10T21:32:59Z", 27)])

# R2 (second interval).
R2 = "20261211-bbbb"
# f: first second of the interval, 60 min, pass, delegated (kept 30 s later), load 107.9.
bg(R2, "B#1.json", CP, t("2026-12-10T21:36:00"), t("2026-12-10T22:36:00"), "completed")
kept("f.log", "2026-12-10T21:36:30Z", R2, "B#1", "run", ["line", DELEG], 0)
# g: 10 min, failure with exit code 4 (kept 20 s later), load sample 181 s old -> unknown.
bg(R2, "B#2.json", CP, t("2026-12-11T01:00:00"), t("2026-12-11T01:10:00"), "failed")
kept("g.log", "2026-12-11T01:00:20Z", R2, "B#2", "run", ["check-push: 베이스가 오래됨"], 4)
kept("g-other-stage.log", "2026-12-11T01:00:05Z", R2, "B#9", "run", ["x"], 0)   # stage mismatch: unjoined
# h: never ended; kept file has no tail; load 108.
bg(R2, "B#3.json", CP, t("2026-12-11T02:00:00"))
kept("h.log", "2026-12-11T02:00:10Z", R2, "B#3", "run", ["running"], None)
# i: 40 min, pass, delegated, load 50.
bg(R2, "B#4.json", CP, t("2026-12-11T03:00:00"), t("2026-12-11T03:40:00"), "completed")
kept("i.log", "2026-12-11T03:00:02Z", R2, "B#4", "run", [DELEG], 0)
# A file between the two launches of B#4 belongs to neither.
kept("between.log", "2026-12-11T03:45:00Z", R2, "-", "run", ["x"], 0)
kept("items.log", "2026-12-11T03:10:00Z", R2, "B#4", "items", ["x"], 0)          # verb items: not counted
kept("other-run.log", "2026-12-11T03:05:00Z", "20261211-zzzz", "-", "run", ["x"], 0)  # no such run: unjoined
# j: 30 min, pass, local; its file starts 3 s before launch with stage "-"; load 10.
bg(R2, "B#4.json", CP, t("2026-12-11T03:50:00"), t("2026-12-11T04:20:00"), "completed")
kept("j.log", "2026-12-11T03:49:57Z", R2, "-", "run", ["local"], 0)
host_load(R2, [("2026-12-10T21:35:00Z", 107.9), ("2026-12-11T00:56:59Z", 1),
               ("2026-12-11T01:59:00Z", 108), ("2026-12-11T02:59:00Z", 50), ("2026-12-11T03:49:00Z", 10)])
# Pushes of PR 10: 09:00 (stage log) and 09:30 (shift log) count, an error at
# 09:45 and a push after the merge at 10:30 do not -> P = 09:30.
push(R2, "B#1.json", "seg/20261211-bbbb-A", t("2026-12-11T09:00:00"))
push(R2, "shift-1.json", "seg/20261211-bbbb-A", t("2026-12-11T09:30:00"))
push(R2, "shift-1.json", "seg/20261211-bbbb-A", t("2026-12-11T09:45:00"), is_error=True)
push(R2, "B#1.json", "seg/20261211-bbbb-A", t("2026-12-11T10:30:00"))

# R3.
R3 = "20261212-cccc"
# k: last second of the second interval, 10 min, pass, no output, no sample before it.
# Its stage differs from l's, so l's file (inside k's window) is not k's to take.
bg(R3, "C#3.json", CP, t("2026-12-12T06:46:59"), t("2026-12-12T06:56:59"), "completed")
# l: first second of the third interval, 60 min, pass, delegated, load 200.
bg(R3, "C#1.json", CP, t("2026-12-12T06:47:00"), t("2026-12-12T07:47:00"), "completed")
kept("l.log", "2026-12-12T06:47:03Z", R3, "C#1", "run", [DELEG], 0)
# m: 15 min, failure, no output, load 5; end from the notification only.
bg(R3, "C#2.json", CP, t("2026-12-12T08:00:00"), t("2026-12-12T08:15:00"), "failed", mode="notify")
host_load(R3, [("2026-12-12T06:46:59.500Z", 200), ("2026-12-12T07:59:30Z", 5)])
push(R3, "C#1.json", "seg/20261212-cccc-A", t("2026-12-12T06:30:00"))
push(R3, "C#2.json", "seg/20261212-cccc-B", t("2026-12-12T06:00:00"))

for (run, name), lines in logs.items():
    d = os.path.join(root, run, "log")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, name), "w") as f:
        for o in lines:
            f.write(json.dumps(o, ensure_ascii=False) + "\n")

prs = [
    {"number": 10, "headRefName": "seg/20261211-bbbb-A", "headRefOid": "s10", "mergedAt": "2026-12-11T10:00:00Z"},
    {"number": 11, "headRefName": "seg/20261211-bbbb-B", "headRefOid": "s11", "mergedAt": "2026-12-11T12:00:00Z"},
    {"number": 12, "headRefName": "seg/20261212-cccc-A", "headRefOid": "s12", "mergedAt": "2026-12-12T06:46:59Z"},
    {"number": 13, "headRefName": "seg/20261212-cccc-B", "headRefOid": "s13", "mergedAt": "2026-12-12T06:47:00Z"},
    {"number": 14, "headRefName": "feature/x", "headRefOid": "s14", "mergedAt": "2026-12-11T10:00:00Z"},
    {"number": 15, "headRefName": "seg/20261202-old0-A", "headRefOid": "s15", "mergedAt": "2026-12-03T10:00:00Z"},
]
with open(os.path.join(fix, "pr-list.json"), "w") as f:
    json.dump(prs, f)


def runs_file(sha, pages):
    with open(os.path.join(fix, "runs-%s.json" % sha), "w") as f:
        for page in pages:
            f.write(json.dumps({"total_count": len(page), "check_runs": [
                {"name": nm, "completed_at": at} for nm, at in page]}) + "\n")


# PR 10: two pages; the latest required end is gate-required 09:50 (foo is not required).
runs_file("s10", [[("lint-required", "2026-12-11T09:40:00Z")],
                  [("gate-required", "2026-12-11T09:50:00Z"), ("foo", "2026-12-11T09:59:00Z")]])
# PR 11: no required run -> fallback to the latest of all, 11:20.
runs_file("s11", [[("foo", "2026-12-11T11:20:00Z"), ("bar", None)]])
# PR 12: the required end is before the push -> CI wait 0.
runs_file("s12", [[("notify-macos-required", "2026-12-12T06:20:00Z")]])
runs_file("s13", [[("gate-required", "2026-12-12T06:10:00Z")]])
# PR 11 has no push in the logs -> the earliest suite, 10:50.
with open(os.path.join(fix, "suites-s11.json"), "w") as f:
    json.dump({"total_count": 2, "check_suites": [{"id": 1, "created_at": "2026-12-11T11:00:00Z"},
                                                  {"id": 2, "created_at": "2026-12-11T10:50:00Z"}]}, f)
PY

python3 "$tmp/gen.py" "$tmp" || { echo "FAIL: fixture generation" >&2; exit 1; }

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'SH'
#!/usr/bin/env bash
# gh double: answers `pr list` and the two commit endpoints from fixture files.
fix="$GH_FIXTURE_DIR"
echo "$*" >> "$fix/calls.log"
if [ "$1 $2" = "pr list" ]; then cat "$fix/pr-list.json"; exit 0; fi
if [ "$1" = "api" ]; then
  for a in "$@"; do path="$a"; done
  sha=$(printf '%s' "$path" | awk -F/ '{print $5}')
  case "$path" in
    */check-runs) f="$fix/runs-$sha.json" ;;
    */check-suites) f="$fix/suites-$sha.json" ;;
    *) exit 1 ;;
  esac
  if [ -f "$f" ]; then cat "$f"; else echo '{"total_count":0}'; fi
  exit 0
fi
exit 1
SH
chmod +x "$tmp/bin/gh"

run_measure() {
  GH_FIXTURE_DIR="$tmp/gh" PATH="$tmp/bin:$PATH" python3 "$measure" \
    --runs-root "$tmp/runs" --keep-dir "$tmp/keep" --repo o/r --until 2026-12-13T12:00:00Z "$@"
}

run_measure > "$tmp/out.md" 2> "$tmp/err.txt"
check "exit code 0" "$?" "0"
check "nothing on stderr" "$(cat "$tmp/err.txt")" ""

L1='2026-12-04T00:00:00Z ~ 2026-12-10T21:36:00Z (기준)'
L2='2026-12-10T21:36:00Z ~ 2026-12-12T06:47:00Z'
L3='2026-12-12T06:47:00Z ~ 2026-12-13T12:00:00Z'

if grep -qE '^## check-push 재측정 \([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\)$' "$tmp/out.md"; then
  pass "title line"
else
  fail "title line"
fi
has_line "interval line" "구간: $L1 · $L2 · $L3"

# ---- runs by class -------------------------------------------------------------
# Baseline: a (30m pass) and b (20m fail); the skipped R0 run, the foreground,
# verify, items and shift-log runs are absent. Median 25, p90 = 2nd of 2 = 30.
has_line "baseline total" "| $L1 | 전체 | 2 | 25분 / 30분 | 50% | 없음 |"
has_line "baseline delegated empty" "| $L1 | 포화 위임 | 0 | 없음 | 없음 | 없음 |"
has_line "baseline local empty" "| $L1 | 로컬 끝까지 | 0 | 없음 | 없음 | 없음 |"
has_line "baseline no output" "| $L1 | 출력 없음 | 2 | 25분 / 30분 | 50% | 없음 |"
# Second: f 60, g 10 (exit 4), h unended, i 40, j 30, k 10 -> 6 runs, ended
# 10,10,30,40,60 -> median 30, p90 = 5th of 5 = 60; pass 4 / (5 - 1).
has_line "second total" "| $L2 | 전체 | 6 | 30분 / 60분 | 100% | 1 |"
has_line "second delegated" "| $L2 | 포화 위임 | 2 | 50분 / 60분 | 100% | 0 |"
has_line "second local (exit 4 out of the denominator)" "| $L2 | 로컬 끝까지 | 3 | 20분 / 30분 | 100% | 1 |"
has_line "second no output" "| $L2 | 출력 없음 | 1 | 10분 / 10분 | 100% | 없음 |"
# Third: l 60 pass delegated, m 15 fail -> median 37.5 rounds half up to 38.
has_line "third total" "| $L3 | 전체 | 2 | 38분 / 60분 | 50% | 0 |"
has_line "third delegated" "| $L3 | 포화 위임 | 1 | 60분 / 60분 | 100% | 0 |"
has_line "third local empty" "| $L3 | 로컬 끝까지 | 0 | 없음 | 없음 | 없음 |"
has_line "third no output" "| $L3 | 출력 없음 | 1 | 15분 / 15분 | 0% | 없음 |"

# ---- load1 ---------------------------------------------------------------------
has_line "load header" "| 시작 시점 load1 | $L1 | $L2 | $L3 |"
has_line "load < 27 (26.9, 10, 5)" "| 27 미만 | 100% (1건), 중앙값 30분 | 100% (1건), 중앙값 30분 | 0% (1건), 중앙값 15분 |"
has_line "load 27..108 (27 at 180 s, 107.9, 50)" "| 27 ~ 108 | 0% (1건), 중앙값 20분 | 100% (2건), 중앙값 50분 | 없음 |"
has_line "load >= 108 (108 unended, 200)" "| 108 이상 | 없음 | 없음 (1건), 중앙값 없음 | 100% (1건), 중앙값 60분 |"
has_line "load unknown (181 s old, none before)" "| 미상 | 없음 | 100% (2건), 중앙값 10분 | 없음 |"
header=$(grep -F '시작 시점 load1 |' "$tmp/out.md")
if python3 -c 'import re,sys; sys.exit(0 if re.search(r"^\s*\|.*load1", sys.argv[1]) else 1)' "$header"; then
  pass "load header matches the C2 check regex"
else
  fail "load header matches the C2 check regex"
fi

# ---- queue wait and check time -------------------------------------------------
# Second: waits 30,20,10,2,0 s -> median 10 s = 0분, p90 30 s = 1분 (half up);
# checks 3570,580,2398,1803 s -> median 2100.5 s = 35분, p90 3570 s = 60분.
has_line "baseline queue" "| $L1 | 0 | 없음 | 없음 |"
has_line "second queue" "| $L2 | 5 | 0분 / 1분 | 35분 / 60분 |"
has_line "third queue" "| $L3 | 1 | 0분 / 0분 | 60분 / 60분 |"

# ---- pull requests -------------------------------------------------------------
# Second: PR 10 (P 09:30 from the shift log, C 09:50) 30/20, PR 11 (suite
# fallback 10:50, CI fallback 11:20) 70/30, PR 12 merged on the last second
# 16m59s/0 -> 30/70 and 20/30. Third: PR 13 47/10. PR 14 and 15 are excluded.
has_line "baseline PRs" "| $L1 | 0 | 없음 | 없음 | 0 | 0 |"
has_line "second PRs with fallbacks" "| $L2 | 3 | 30분 / 70분 | 20분 / 30분 | 1 | 1 |"
has_line "third PRs" "| $L3 | 1 | 47분 / 47분 | 10분 / 10분 | 0 | 0 |"
if grep -q 'commits/s14/' "$tmp/gh/calls.log" || grep -q 'commits/s15/' "$tmp/gh/calls.log"; then
  fail "excluded PRs are not looked up"
else
  pass "excluded PRs are not looked up"
fi
if grep -q 'commits/s10/check-suites' "$tmp/gh/calls.log"; then
  fail "a PR with a logged push reads no suites"
else
  pass "a PR with a logged push reads no suites"
fi

# ---- not counted ---------------------------------------------------------------
# h unended; g exit 4; the B#9, between-launch and unknown-run files unjoined
# (the items file is not a run); g and k load unknown.
has_line "not counted" "- 끝나지 않은 실행 1건 · 종료 코드 4 1건(통과 비율 분모에서 뺌) · 잇지 못한 보존 파일 3개 · load1 미상 2건"

# ---- bound arguments replace the defaults --------------------------------------
run_measure --since 2026-12-05T00:00:00Z --bound 2026-12-11T00:00:00Z > "$tmp/out2.md" 2>/dev/null
check "one bound gives two intervals" "$(grep -c '^| .* | 전체 | ' "$tmp/out2.md")" "2"

# ---- usage errors --------------------------------------------------------------
python3 "$measure" --runs-root "$tmp/runs" --keep-dir "$tmp/keep" > /dev/null 2>&1
check "missing --repo is a usage error" "$?" "2"
run_measure --bound 2026-12-20T00:00:00Z > /dev/null 2>&1
check "a bound after --until is a usage error" "$?" "2"

# ---- gh failure leaves the PR table empty --------------------------------------
py=$(command -v python3)
GH_FIXTURE_DIR="$tmp/gh" PATH="$tmp/nobin:/usr/bin:/bin" "$py" "$measure" \
  --runs-root "$tmp/runs" --keep-dir "$tmp/keep" --repo o/r --until 2026-12-13T12:00:00Z \
  > "$tmp/out3.md" 2> "$tmp/err3.txt"
check "gh missing still exits 0" "$?" "0"
if grep -qF "| $L2 | 없음 | 없음 | 없음 | 없음 | 없음 |" "$tmp/out3.md" && grep -q 'gh pr list 실패' "$tmp/err3.txt"; then
  pass "gh missing empties the PR table and says why"
else
  fail "gh missing empties the PR table and says why"
fi

echo "test-measure-check-push: $passed passed, $failures failed"
[ "$failures" -eq 0 ]
