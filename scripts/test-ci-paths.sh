#!/usr/bin/env bash
# Test scripts/ci-paths.sh.
#
# THE FIXTURES ARE BUILT UNDER `mktemp -d`, NOT COMMITTED. `match` reads the
# list out of a commit, so each case is a small repository whose commits carry
# the list and the changes under test. `check` reads a working tree, so its
# cases are trees with a list, workflow files and, for the ruleset case, a
# ruleset file, pointed at with CI_PATHS_ROOT.
#
# Every `match` case asserts the exit code, and the three classes (0 match,
# 1 no match, 2 cannot be judged) are each exercised. The number of assertions
# that ran is held to a floor, which catches a sweep that collapsed.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
CP="$script_dir/ci-paths.sh"

if [[ ! -f "$CP" ]]; then
  echo "FAIL: 판정기가 없다: $CP" >&2
  exit 2
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-ci-paths-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

ASSERTION_FLOOR=28

passed=0
failures=0
assertions=0
seen_0=0
seen_1=0
seen_2=0

g() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }

expect() {
  # expect <name> <want> <got> [detail]
  assertions=$((assertions + 1))
  if [[ "$3" == "$2" ]]; then
    passed=$((passed + 1))
    echo "PASS: $1"
  else
    failures=$((failures + 1))
    echo "FAIL: $1 (기대 「$2」, 실제 「$3」)" >&2
    [[ -z "${4:-}" ]] || printf '%s\n' "$4" | sed 's/^/    /' >&2
  fi
}

match_case() {
  # match_case <name> <want-exit> <workflow> <base> <head>
  local ec=0
  (cd "$R" && bash "$CP" match "$3" "$4" "$5") >"$WORK/out" 2>"$WORK/err" || ec=$?
  case "$ec" in 0) seen_0=1 ;; 1) seen_1=1 ;; 2) seen_2=1 ;; esac
  expect "$1" "$2" "$ec" "$(cat "$WORK/err")"
}

list_rows() {
  # list_rows <kind> <workflow> <value>... — one row per value.
  local k=$1 w=$2
  shift 2
  for v in "$@"; do printf '%s\t%s\t%s\n' "$k" "$w" "$v"; done
}

# --- match -------------------------------------------------------------------

R="$WORK/repo"
mkdir -p "$R/scripts" "$R/a" "$R/docs"
{
  printf '# 주석 줄과 빈 줄은 건너뛴다\n\n'
  list_rows 문맥 lint lint-required
  list_rows 경로 lint 'scripts/**' 'README.md' 'a/*.sh'
  list_rows 경로 gate 'x.txt'
  list_rows 경로 bad 'scripts/**' '**.md'
  list_rows 경로 qmark 'a/?.sh'
  list_rows 경로 neg '!docs/**'
  list_rows 경로 bracket 'a/[ab].sh'
  list_rows 경로 midstar 'a/**/b.sh'
} > "$R/scripts/ci-paths.tsv"
printf 'x\n' > "$R/scripts/x.sh"
printf 'r\n' > "$R/README.md"
(cd "$R" && g init -q && g add -A && g commit -q -m c0) || { echo "FAIL: 픽스처 레포를 만들지 못했다" >&2; exit 2; }
C0=$(cd "$R" && git rev-parse HEAD)

mk_commit() {
  # mk_commit <path> — a commit on top of C0 that adds <path>; prints its sha.
  (cd "$R" && g checkout -q "$C0" && mkdir -p "$(dirname "$1")" && printf 'y\n' > "$1" && g add -A && g commit -q -m "add $1" && git rev-parse HEAD)
}

H_DEEP=$(mk_commit scripts/deep/y.sh)
H_DOC=$(mk_commit docs/z.md)
H_ASH=$(mk_commit a/c.sh)
H_ASUB=$(mk_commit a/b/c.sh)
H_README=$(mk_commit README.md.bak)

match_case "match: \`**\` 접두는 하위 디렉터리를 건넌다" 0 lint "$C0" "$H_DEEP"
match_case "match: 패턴에 맞지 않는 경로는 안 걸린다" 1 lint "$C0" "$H_DOC"
match_case "match: 한 조각 안의 \`*\` 는 맞는다" 0 lint "$C0" "$H_ASH"
match_case "match: \`*\` 는 \`/\` 를 건너지 않는다" 1 lint "$C0" "$H_ASUB"
match_case "match: 정확한 경로는 접두로 맞지 않는다" 1 lint "$C0" "$H_README"
match_case "match: \`**\` 가 끝 조각이 아닌 꼴은 판정 불가다" 2 bad "$C0" "$H_DOC"
match_case "match: \`?\` 는 판정 불가다" 2 qmark "$C0" "$H_ASH"
match_case "match: \`!\` 로 시작하는 부정은 판정 불가다" 2 neg "$C0" "$H_DOC"
match_case "match: \`[\` 는 판정 불가다" 2 bracket "$C0" "$H_ASH"
match_case "match: 가운데 \`**\` 는 판정 불가다" 2 midstar "$C0" "$H_ASH"
match_case "match: 목록에 없는 워크플로는 판정 불가다" 2 nosuch "$C0" "$H_DEEP"
match_case "match: 읽을 수 없는 head 는 판정 불가다" 2 lint "$C0" deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
match_case "match: 읽을 수 없는 베이스는 판정 불가다" 2 lint nosuchref "$H_DEEP"

# The head tree's list, not the working tree's: the working tree's list names
# docs/**, the head's does not.
(cd "$R" && g checkout -q "$H_DOC" && list_rows 경로 lint 'docs/**' >> scripts/ci-paths.tsv)
match_case "match: 작업 트리가 아니라 head 트리의 목록을 읽는다" 1 lint "$C0" "$H_DOC"
(cd "$R" && g checkout -q -- scripts/ci-paths.tsv)

# A head whose tree has no list cannot be judged.
H_NOLIST=$(cd "$R" && g checkout -q "$H_DEEP" && g rm -q scripts/ci-paths.tsv && g commit -q -m nolist && git rev-parse HEAD)
match_case "match: 목록이 없는 head 는 판정 불가다" 2 lint "$C0" "$H_NOLIST"

# A head whose list carries a row of two fields cannot be judged.
H_BROKEN=$(cd "$R" && g checkout -q "$H_DEEP" && printf '경로\tlint\n' >> scripts/ci-paths.tsv && g add -A && g commit -q -m broken && git rev-parse HEAD)
match_case "match: 세 칸이 아닌 행은 판정 불가다" 2 lint "$C0" "$H_BROKEN"

# The change is taken from the merge-base: a base that moved on with a matching
# path does not make a head that changed only docs/ match.
B_MOVED=$(mk_commit scripts/on-base.sh)
match_case "match: 바뀐 경로는 merge-base 부터 head 까지다" 1 lint "$B_MOVED" "$H_DOC"
match_case "match: 같은 merge-base 에서 head 쪽의 변경은 걸린다" 0 lint "$B_MOVED" "$H_DEEP"

# --- context and patterns ----------------------------------------------------

out=$(CI_PATHS_ROOT="$R" bash "$CP" context lint 2>/dev/null)
expect "context: 워크플로의 집약 체크 이름" "lint-required" "$out"
out=$(CI_PATHS_ROOT="$R" bash "$CP" patterns lint 2>/dev/null)
expect "patterns: 목록 순서대로 한 줄씩" "$(printf 'scripts/**\nREADME.md\na/*.sh')" "$out"
ec=0; CI_PATHS_ROOT="$R" bash "$CP" context gate >/dev/null 2>&1 || ec=$?
expect "context: 문맥 행이 없는 워크플로는 종료 2" 2 "$ec"
ec=0; CI_PATHS_ROOT="$WORK/none" bash "$CP" patterns lint >/dev/null 2>&1 || ec=$?
expect "patterns: 목록이 없는 루트는 종료 2" 2 "$ec"

# --- check -------------------------------------------------------------------

mk_tree() {
  # mk_tree <dir> — a tree that passes `check`: three aggregate jobs, the
  # notify-macos push paths equal to its patterns.
  local d=$1
  mkdir -p "$d/scripts" "$d/.github/workflows"
  {
    list_rows 문맥 lint lint-required
    list_rows 문맥 gate gate-required
    list_rows 문맥 notify-macos notify-macos-required
    list_rows 경로 lint 'scripts/**'
    list_rows 경로 gate 'scripts/test-gate.sh'
    list_rows 경로 notify-macos 'scripts/test-active-notify-*.sh' 'Makefile'
  } > "$d/scripts/ci-paths.tsv"
  for w in lint gate; do
    printf 'name: %s\non:\n  pull_request:\njobs:\n  %s-required:\n    name: %s-required\n    runs-on: ubuntu-24.04\n    steps:\n      - run: true\n' \
      "$w" "$w" "$w" > "$d/.github/workflows/$w.yml"
  done
  printf "name: notify-macos\non:\n  pull_request:\n  push:\n    branches:\n      - master\n    paths: &p\n      - 'scripts/test-active-notify-*.sh'\n      - 'Makefile'\njobs:\n  notify-macos-required:\n    name: notify-macos-required\n    runs-on: ubuntu-24.04\n    steps:\n      - run: true\n" \
    > "$d/.github/workflows/notify-macos.yml"
}

check_case() {
  # check_case <name> <want-exit> <dir>
  local ec=0
  CI_PATHS_ROOT="$3" bash "$CP" check >"$WORK/out" 2>"$WORK/err" || ec=$?
  expect "$1" "$2" "$ec" "$(cat "$WORK/err")"
}

mk_tree "$WORK/ok"
check_case "check: 맞는 트리는 통과한다" 0 "$WORK/ok"

mk_tree "$WORK/jobname"
printf 'name: gate\non:\n  pull_request:\njobs:\n  gate-required:\n    name: gate-req\n    runs-on: ubuntu-24.04\n    steps:\n      - run: true\n' \
  > "$WORK/jobname/.github/workflows/gate.yml"
check_case "check: 집약 잡의 name 이 목록과 다르면 실패한다" 1 "$WORK/jobname"

mk_tree "$WORK/jobkey"
printf 'name: lint\non:\n  pull_request:\njobs:\n  required:\n    name: lint-required\n    runs-on: ubuntu-24.04\n    steps:\n      - run: true\n' \
  > "$WORK/jobkey/.github/workflows/lint.yml"
check_case "check: 집약 잡의 키가 목록과 다르면 실패한다" 1 "$WORK/jobkey"

mk_tree "$WORK/pushorder"
LC_ALL=C awk -F '\t' '!($1 == "경로" && $2 == "notify-macos")' "$WORK/pushorder/scripts/ci-paths.tsv" > "$WORK/pushorder/rest"
{ cat "$WORK/pushorder/rest"; list_rows 경로 notify-macos 'Makefile' 'scripts/test-active-notify-*.sh'; } > "$WORK/pushorder/scripts/ci-paths.tsv"
check_case "check: push paths 의 순서가 목록과 다르면 실패한다" 1 "$WORK/pushorder"

mk_tree "$WORK/pushmore"
list_rows 경로 notify-macos 'scripts/lib.sh' >> "$WORK/pushmore/scripts/ci-paths.tsv"
check_case "check: 목록에만 있는 notify-macos 패턴은 실패한다" 1 "$WORK/pushmore"

ruleset() {
  # ruleset <dir> <context>... — a ruleset file requiring those contexts.
  local d=$1 c js=""
  shift
  for c in "$@"; do js="$js${js:+,}{\"context\":\"$c\"}"; done
  mkdir -p "$d/.github/rulesets"
  printf '{"name":"master-required-checks","target":"branch","enforcement":"active","rules":[{"type":"deletion"},{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[%s]}}]}\n' \
    "$js" > "$d/.github/rulesets/master-required-checks.json"
}

mk_tree "$WORK/rs-ok"
ruleset "$WORK/rs-ok" gate-required lint-required notify-macos-required
check_case "check: 룰셋의 필수 문맥이 목록의 이름 셋과 같으면 통과한다" 0 "$WORK/rs-ok"

mk_tree "$WORK/rs-short"
ruleset "$WORK/rs-short" lint-required gate-required
check_case "check: 룰셋의 필수 문맥이 모자라면 실패한다" 1 "$WORK/rs-short"

mk_tree "$WORK/rs-extra"
ruleset "$WORK/rs-extra" lint-required gate-required notify-macos-required rest-tests
check_case "check: 룰셋에 목록 밖의 문맥이 있으면 실패한다" 1 "$WORK/rs-extra"

check_case "check: 실제 트리는 통과한다" 0 "$repo_root"

# --- sweep-wide checks -------------------------------------------------------

if (( seen_0 == 0 )) || (( seen_1 == 0 )) || (( seen_2 == 0 )); then
  echo "FAIL: 종료 코드 커버리지 — 0=$seen_0 1=$seen_1 2=$seen_2, 셋이 전부 나와야 한다" >&2
  failures=$((failures + 1))
fi

if (( assertions < ASSERTION_FLOOR )); then
  echo "FAIL: 실행된 단언이 $assertions 개로 하한 $ASSERTION_FLOOR 미만이다 — 사례 순회가 무너졌다" >&2
  failures=$((failures + 1))
fi

printf 'test-ci-paths: %d passed, %d failed, %d assertions\n' "$passed" "$failures" "$assertions"

if (( failures > 0 )); then
  exit 1
fi
exit 0
