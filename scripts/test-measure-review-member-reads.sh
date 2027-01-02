#!/usr/bin/env bash
# Test scripts/measure-review-member-reads.py against a synthetic runs root
# built under a mktemp directory.
#
# Nothing here reads a real home directory: the script takes the runs root as a
# required argument, and the fixture is generated below. Every expected value
# is counted by hand from the small streams the generator writes; the comments
# beside each call give the counts.
#
# Usage: bash scripts/test-measure-review-member-reads.sh

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
measure="$script_dir/measure-review-member-reads.py"

failures=0
passed=0

pass() { passed=$((passed + 1)); echo "PASS: $1"; }
fail() { failures=$((failures + 1)); echo "FAIL: $1" >&2; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 — got '$2', want '$3'"; fi; }

tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-measure-review-member-reads.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# ---- fixture generator -------------------------------------------------------

cat > "$tmp/gen.py" <<'PY'
import json, os, sys

base = sys.argv[1]
root = os.path.join(base, "runs")
repo = os.path.join(base, "repo")
DAY0 = 4070908800  # 2099-01-01T00:00:00Z
A, B, C, SHORT = "a" * 30, "b" * 40, "c" * 25, "d" * 24


def put(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def marker(role, rnd):
    return "할 일\n<!-- cc-witness: %s %s complete 0123abcd -->" % (role, rnd)


class Log(object):
    def __init__(self):
        self.lines = [{"type": "system", "subtype": "init"}]
        self.n = 0

    def assistant(self, mid, block, parent, creation, model="model-x"):
        self.lines.append({"type": "assistant", "parent_tool_use_id": parent, "message": {
            "id": mid, "role": "assistant", "model": model, "content": [block],
            "usage": {"cache_creation_input_tokens": creation}}})

    def dispatch(self, tid, tool, text):
        key = "prompt" if tool == "Agent" else "message"
        # The lead's own cache write never enters a member figure.
        self.assistant("lead_" + tid, {"type": "tool_use", "id": tid, "name": tool,
                                       "input": {key: text}}, None, 99999)

    def result(self, cid, text, parent):
        self.lines.append({"type": "user", "parent_tool_use_id": parent, "message": {
            "role": "user", "content": [{"type": "tool_result", "tool_use_id": cid,
                                         "content": [{"type": "text", "text": text}]}]}})

    def call(self, mid, parent, creation, name, inp, text, model="model-x"):
        self.n += 1
        cid = "c%d" % self.n
        self.assistant(mid, {"type": "tool_use", "id": cid, "name": name, "input": inp},
                       parent, creation, model)
        self.result(cid, text, parent)
        return cid

    def write(self, run, name):
        put(os.path.join(root, run, "log", name + ".json"),
            "".join(json.dumps(o, ensure_ascii=False) + "\n" for o in self.lines) + "not json\n")


def read(path, **kw):
    return dict(file_path=path, **kw)


def review(seg, attempt, end="정상 완료"):
    return ("- `stage-result` | 교대=1 | 세그먼트=%s | 스테이지=%s | 종류=review | 종료 코드=0 | "
            "실행 버전=%d | 세션 id=s | 종단 부류=%s | 실패 서명=없음 | prev=x" % (seg, seg, attempt, end))


def cycle(seg, p0, p1, report, mode="전체"):
    return ("- `cycle` | 교대=1 | 세그먼트=%s | 사이클=1 | P0=%s | P1=%s | 리뷰 HEAD=h | "
            "리포트 경로=%s | 모드=%s | 계기=첫 리뷰 | prev=x" % (seg, p0, p1, report, mode))


def report(name, counts):
    path = os.path.join(repo, "docs", "reviews", name)
    put(path, "# 리뷰\n\n- **발견 요약**: 🔴 P0 %s | 🟠 P1 %s | 🟡 P2 %s | 🟢 P3 %s\n" % counts)
    return path


def run(name, day, version, rows):
    d = os.path.join(root, name)
    ledger = os.path.join(repo, "docs", "pipeline-run", name + ".md")
    put(ledger, "# 원장\n\n" + "\n".join(rows) + "\n")
    put(os.path.join(d, "ledger-path"), ledger + "\n")
    put(os.path.join(d, "started-at"), "%d\n" % (DAY0 + day * 86400))
    if version:
        put(os.path.join(d, "plugin/cc-cmds/.claude-plugin/plugin.json"),
            json.dumps({"version": version}))
    os.makedirs(os.path.join(d, "log"), exist_ok=True)


def small(run_name, log_name, creation, model):
    """One dispatch, one request, no tool call."""
    g = Log()
    g.dispatch("t1", "Agent", marker("logic", "1"))
    g.assistant("m1", {"type": "text", "text": "끝"}, "t1", creation, model)
    g.write(run_name, log_name)


os.makedirs(os.path.join(repo, ".git"))

# Review run-a/A#1: three dispatches, two roles, two rounds.
g = Log()
g.dispatch("t1", "Agent", marker("logic", "1"))
g.dispatch("t2", "Agent", marker("security", "1"))
# Message m1 repeats: 1, then its last value 100. Whole read, 2+30+1+2+40 = 75
# characters; lines A and B are first (70).
g.assistant("m1", {"type": "text", "text": "읽는다"}, "t1", 1)
g.call("m1", "t1", 100, "Read", read("/w/x.py"), "1\t%s\n2\t%s" % (A, B))
# Partial read, 5+1+1+30 = 37; A again in the same dispatch (30). Its result
# record is repeated and counts once.
cid = g.call("m2", "t1", 50, "Read", read("/w/x.py", offset=1, limit=1), "     1→%s" % A)
g.result(cid, "     1→%s" % A, "t1")
# Bash, 30+1+24 = 55; A from another role (30), the 24-character line is too short.
g.call("m3", "t2", 200, "Bash", {"command": "cat x"}, "%s\n%s" % (A, SHORT))
# Witness 33, shared 44 + 11 = 55: neither enters the overlap.
g.call("m3", "t2", 200, "Read", read("/s/cc-team-witness-r.A-1.Xy/logic.md"), "w" * 33)
g.call("m3", "t2", 200, "Read", read("/r/lead-read/p.md", offset=1), "s" * 44)
g.call("m3", "t2", 200, "Read", read("/r/plugin/cc-cmds/skills/_common/x.md"), "s" * 11)
g.dispatch("t3", "SendMessage", marker("logic", "2"))
# Whole read, 2+30+1+2+25 = 60; A from the same role's other round (30), C first (25).
g.call("m4", "t3", 300, "Read", read("/w/x.py"), "1\t%s\n2\t%s" % (A, C))
# Saved result 40; B from the same role's other round (40).
g.call("m5", "t3", 30, "Read", read("/p/tool-results/t.txt"), B)
# Other tools 26 + 28 = 54; the Grep line is first (26), a Glob result is not compared.
g.call("m5", "t3", 30, "Grep", {"pattern": "g"}, "g" * 26)
g.call("m5", "t3", 30, "Glob", {"pattern": "*"}, "h" * 28)
g.write("run-a", "A#1")

# Review run-a/A#3: two dispatches without a role of their own — no marker, and
# the marker's template. A is first (30), then another role's (30).
g = Log()
g.dispatch("t1", "Agent", "표식 없음")
g.dispatch("t2", "Agent", "<!-- cc-witness: {role-slug} {round/phase} complete {nonce} -->")
g.call("m1", "t1", 120, "Read", read("/w/x.py", limit=1), A)
g.call("m2", "t2", 80, "Read", read("/w/x.py", limit=1), A)
g.write("run-a", "A#3")

# Review run-a/C#1 has no member request; the lead read by itself.
g = Log()
g.call("m1", None, 500, "Read", read("/w/x.py"), A)
g.write("run-a", "C#1")
small("run-a", "A#4", 7777, "model-x")

differs = report("differs.md", ("0건", "2건", "3건", "1건"))
unknown = report("unknown.md", ("1건", "9건", "미상", "0건"))
report("relative.md", ("1건", "0건", "5건", "7건"))
late = report("late.md", ("50건", "50건", "50건", "50건"))

run("run-a", 0, "3.114.4", [
    review("A", 1),
    cycle("B", 0, 99, late),                 # another segment's row
    cycle("A", 0, 1, differs),               # the report says P1 2
    review("A", 3),
    cycle("A", 1, 4, unknown, "증분"),       # P2 미상: P0 1, P1 4 from the row
    review("A", 4, "비정상 종료"),
    cycle("A", 0, 0, late),
    review("B", 1),                          # no log
    review("C", 1),                          # no member
    cycle("C", 0, 0, late),
])
small("run-b", "A#1", 10, "model-x")
small("run-b", "D#1", 10, "model-y")
small("run-b", "E#1", 10, "model-y")
run("run-b", 1, "3.114.8", [
    review("A", 1),
    cycle("A", 0, 3, "/없는/리포트.md"),     # the report is missing
    review("D", 1),
    cycle("D", 1, 0, "docs/reviews/relative.md"),
    review("E", 1),                          # the next cycle row is E#2's
    review("E", 2, "비정상 종료"),
    cycle("E", 9, 9, late),
])
small("run-c", "A#1", 1000, "model-x")
run("run-c", 2, "3.115.0", [review("A", 1), cycle("A", 0, 0, late)])
small("run-d", "A#1", 2000, "model-x")
run("run-d", 3, None, [review("A", 1), cycle("A", 0, 0, late)])
os.makedirs(os.path.join(root, "not-a-run"))
os.makedirs(os.path.join(base, "empty"))
PY
python3 -B "$tmp/gen.py" "$tmp" || { echo "FAIL: fixture generator" >&2; exit 1; }
R="$tmp/runs"

j() { jq -r "$1" <<< "$out"; }
# fig <name> — "n,mean,median" of one figure, rounded to two decimals
fig() { jq -r --arg f "$1" '.figures[$f] | [.n, .mean, .median] | map(if . == null then "-" else (. * 100 | round / 100 | tostring) end) | join(",")' <<< "$out"; }
# one <review id> <figure>... — the figures of one review
one() {
  local id=$1; shift
  jq -r --arg id "$id" '.reviews[] | select(.id == $id) | .figures | [.[$ARGS.positional[]]] | map(tostring) | join(",")' \
    --args "$@" <<< "$out"
}

# ---- one range: 3.114.4 and above, below 3.115.0 -------------------------------

out=$(python3 -B "$measure" --runs-root "$R" --min-plugin-version 3.114.4 --max-plugin-version 3.115.0 --json); rc=$?
check "버전 범위: 아래 경계는 포함, 위 경계는 제외" "$rc,$(j '[.reviews[].id] | join(" ")')" \
  "0,run-a/A#1 run-a/A#3 run-b/A#1 run-b/D#1 run-b/E#1"
check "범위 수: 런, 런이 아닌 항목, 거른 런, 리뷰" \
  "$(j '.scope | [.runs, .skipped_not_run, .skipped_filter, .runs_without_ledger, .reviews] | map(tostring) | join(",")')" "2,1,2,0,5"
check "뺀 리뷰: 정상 완료 아님, 로그 없음, 구성원 없음" \
  "$(j '.excluded | [.["정상 완료 아님"], .["로그 없음"], .["구성원 없음"]] | map(tostring) | join(",")')" "2,1,1"

check "캐시 쓰기: 메시지 id 마다 마지막 값 한 번, 첫 요청, 파견 수" \
  "$(one 'run-a/A#1' cache_creation cache_creation_first dispatches)" "680,600,3"
check "캐시 쓰기: 라운드별" \
  "$(one 'run-a/A#1' cache_creation_round:1 cache_creation_round:2)" "350,330"
check "읽은 글자: 통째, 부분, Bash, 공용, 증인, 저장된 결과, 그 밖, 합" \
  "$(one 'run-a/A#1' chars_code_read_whole chars_code_read_partial chars_bash chars_shared chars_witness chars_saved_result chars_other chars_total)" \
  "135,37,55,55,33,40,54,409"
check "겹친 읽기: 처음, 같은 파견, 같은 역할의 다른 라운드, 다른 역할" \
  "$(one 'run-a/A#1' overlap_first overlap_same_dispatch overlap_same_role overlap_other_role)" "121,30,70,30"
check "역할을 모르는 두 파견은 서로 다른 역할이고 라운드는 미상" \
  "$(one 'run-a/A#3' overlap_first overlap_same_role overlap_other_role cache_creation_round:미상)" "30,0,30,200"

check "리뷰마다의 캐시 쓰기: n, 평균, 중앙값" "$(fig cache_creation)" "5,182,10"
check "파견당 캐시 쓰기" "$(fig cache_creation_per_dispatch)" "5,71.33,10"
check "라운드 값의 n 은 그 라운드가 있는 리뷰 수" \
  "$(fig cache_creation_round:1) $(fig cache_creation_round:2)" "4,95,10 1,330,330"

check "발견 수의 출처" "$(j '[.reviews[].findings_source] | join(",")')" \
  "리포트,cycle 행,cycle 행,리포트,없음"
check "발견 수: 리포트, 미상, 리포트 없음, 상대 경로, cycle 행 없음" \
  "$(j '[.reviews[].findings | [.P0, .P1, .P2, .P3] | map(if . == null then "-" else tostring end) | join("/")] | join(" ")')" \
  "0/2/3/1 1/4/-/- 0/3/-/- 1/0/5/7 -/-/-/-"
check "P0, P1, P2, P3, P0+P1 의 n, 평균, 중앙값" \
  "$(fig P0) $(fig P1) $(fig P2) $(fig P3) $(fig P0+P1)" "4,0.5,0.5 4,2.25,2.5 2,4,4 2,4,4 4,2.75,2.5"
check "뺀 리뷰 수와 리포트가 cycle 행과 다른 리뷰 수" \
  "$(j '.findings | [.from_report, .from_cycle_row, .without_cycle_row, .report_differs] | map(tostring) | join(",")')" "2,2,1,1"
check "버전, 모드, 모델별 리뷰 수" "$(j '.groups | tojson')" \
  '{"version":{"3.114.4":2,"3.114.8":3},"mode":{"미상":1,"전체":3,"증분":1},"model":{"model-x":3,"model-y":2}}'

# ---- filters, table, output file, usage errors ---------------------------------

out=$(python3 -B "$measure" --runs-root "$R" --json)
check "거름이 없으면 버전을 모르는 런도 읽는다" \
  "$(j '[.scope.runs, .scope.reviews, .groups.version["미상"]] | map(tostring) | join(",")')" "4,7,1"
out=$(python3 -B "$measure" --runs-root "$R" --since 2099-01-02 --until 2099-01-03 --json)
check "날짜 범위는 양 끝을 포함한다" "$(j '[.reviews[].id] | join(" ")')" \
  "run-b/A#1 run-b/D#1 run-b/E#1 run-c/A#1"

table=$(python3 -B "$measure" --runs-root "$R" --min-plugin-version 3.114.4 --max-plugin-version 3.115.0); rc=$?
check "표: 종료 코드와 값 줄" "$rc,$(grep -c -x -F \
  -e 'figure | n | mean | median' \
  -e 'cache_creation | 5 | 182.0 | 10' \
  -e 'P2 | 2 | 4.0 | 4.0' <<< "$table")" "0,3"
check "표: 뺀 리뷰, 발견 수의 출처, 모드 줄" "$(grep -c -F \
  -e '리뷰 5 · 뺀 리뷰: 정상 완료 아님 2 · 로그 없음 1 · 구성원 없음 1' \
  -e 'P2·P3 을 뺀 리뷰(cycle 행에서) 2 · cycle 행 없음 1 · 리포트와 cycle 행의 P0·P1 이 다른 리뷰 1' \
  -e '모드별 리뷰 수: 미상 1 · 전체 3 · 증분 1' <<< "$table")" "3"

stdout=$(python3 -B "$measure" --runs-root "$R" --json --out "$tmp/out.json"); rc=$?
check "--out 은 같은 객체를 파일에 쓰고 표준 출력은 비운다" \
  "$rc,$stdout,$(cmp -s "$tmp/out.json" <(python3 -B "$measure" --runs-root "$R" --json) && echo 같음 || echo 다름)" "0,,같음"

out=$(python3 -B "$measure" --runs-root "$tmp/empty" --json); rc=$?
check "읽은 런이 없으면 rc 1, 값은 null" "$rc,$(j '.scope.runs'),$(fig cache_creation)" "1,0,0,-,-"

usage() {  # usage <name> <stderr literal> <args...>
  local name=$1 lit=$2 err; shift 2
  err=$(python3 -B "$measure" "$@" 2>&1 >/dev/null); rc=$?
  check "$name" "$rc,$(grep -c -F -- "$lit" <<< "$err")" "2,1"
}
usage "--runs-root 가 없으면 rc 2" "the following arguments are required: --runs-root" --json
usage "--json 없는 --out 은 rc 2" "--out needs --json" --runs-root "$R" --out "$tmp/x.json"
usage "디렉터리가 아닌 루트는 rc 2" "not a directory: $tmp/없음" --runs-root "$tmp/없음"
usage "버전 형식이 틀리면 rc 2" "expected X.Y.Z" --runs-root "$R" --min-plugin-version 3.114

printf '\n%d passed, %d failed\n' "$passed" "$failures"
[ "$failures" -eq 0 ]
