#!/usr/bin/env bash
# Test scripts/lint-macos-keepset-paths.sh.
#
# THE FIXTURES ARE BUILT UNDER `mktemp -d`, NOT COMMITTED. The change that adds
# this lint declares its own two files and no fixture tree, so each case is a
# miniature repository written at run time — a path list, a workflow, a
# Makefile and the scripts those point at — and `git add`ed so the lint enumerates it the way
# it enumerates the real tree. The unit has to be that large because what is
# under test is the relation between the three. `KEEPSET_ROOT` and
# `KEEPSET_WORKFLOW` are the overrides that make it possible.
#
# Every case asserts the exit code AND the exact set of `<rule>|<target>`
# violations. An exit code alone is satisfied by a lint that failed for some
# other reason, which is how a detector stops detecting with nobody noticing.
#
# Three sweep-wide checks keep the suite from passing vacuously: all three
# classes (OK, FAIL, ERR) are exercised; every rule id the lint can report —
# read out of the lint's own `viol` call sites, so a new rule arrives with its
# obligation — is observed in at least one case; and the number of assertions
# that actually ran is held to a floor, which catches a sweep that collapsed.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
LINT="$script_dir/lint-macos-keepset-paths.sh"

if [[ ! -f "$LINT" ]]; then
  echo "FAIL: lint not found: $LINT" >&2
  exit 2
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/cc-lint-keepset-test.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

ASSERTION_FLOOR=30

passed=0
failures=0
assertions=0
seen_ok=0
seen_fail=0
seen_err=0
observed_ids=""

# The base filter. `pkg/**` is the entry that name equality would get wrong:
# the kept suite under it is named by no glob, only matched by one.
BASE_GLOBS="scripts/test-a.sh
scripts/lib.sh
pkg/**
tests/fixtures/a/**
tests/fixtures/b/**
.github/workflows/w.yml
Makefile"

RUN_LINE='make -j"$(sysctl -n hw.ncpu)" narrow'

mk_repo() {
  # mk_repo <dir> <globs> <rows: list|none> <run-line> <extra-recipe> <extra-suite> [wrap]
  #
  # `list` writes <globs> as the notify-macos rows of scripts/ci-paths.tsv;
  # `none` writes them under another workflow, so the list has no notify-macos
  # row. <run-line> empty writes no `make` step. <extra-recipe> is appended to the
  # section-selecting recipe. <extra-suite> joins the suite list. `wrap` runs
  # every recipe under `scripts/suite-guard.sh`, and arms the make step with a
  # sourced line the way the real workflow does: `scripts/step-arm.sh` is also
  # named as a path by the suite, `scripts/wf-only.sh` by the workflow alone.
  local dir="$1" globs="$2" push="$3" runline="$4" extra_recipe="$5" extra_suite="$6" wrap="${7:-}" g
  local runner="bash"
  mkdir -p "$dir/scripts" "$dir/pkg/sub" "$dir/tests/fixtures/a" "$dir/tests/fixtures/b" \
    "$dir/.github/workflows" "$dir/docs-x"

  printf '%s\n' '#!/usr/bin/env bash' \
    'repo_root=$(cd "$(dirname "$0")/.." && pwd)' \
    '. "$repo_root/scripts/lib.sh"' \
    'cat "$repo_root/tests/fixtures/a/one.txt"' > "$dir/scripts/test-a.sh"
  if [[ "$wrap" == "wrap" ]]; then
    runner="bash scripts/suite-guard.sh"
    printf '%s\n' '#!/usr/bin/env bash' 'bash "$@"' > "$dir/scripts/suite-guard.sh"
    printf '%s\n' 'step_arm_noop() { :; }' > "$dir/scripts/step-arm.sh"
    printf '%s\n' 'wf_only_noop() { :; }' > "$dir/scripts/wf-only.sh"
    printf '%s\n' 'grep -q step_arm_noop "$repo_root/scripts/step-arm.sh"' >> "$dir/scripts/test-a.sh"
  fi
  printf '%s\n' 'lib_noop() { :; }' > "$dir/scripts/lib.sh"
  printf '%s\n' '#!/usr/bin/env bash' \
    'repo_root=$(cd "$(dirname "$0")/../.." && pwd)' \
    'ls "$repo_root/tests/fixtures/b"' > "$dir/pkg/sub/test-b.sh"
  printf 'one\n' > "$dir/tests/fixtures/a/one.txt"
  printf 'two\n' > "$dir/tests/fixtures/b/two.txt"
  printf '%s\n' 'echo unused' > "$dir/docs-x/unused.sh"

  {
    printf 'SUITES := scripts/test-a.sh pkg/sub/test-b.sh%s\n' "$extra_suite"
    printf 'GOALS := $(SUITES:%%=run/%%)\n'
    printf '.PHONY: narrow run-sel $(GOALS)\n'
    printf '$(GOALS): run/%%:\n\t%s $*\n' "$runner"
    printf 'narrow: $(GOALS) run-sel\n'
    printf 'run-sel:\n\t%s scripts/test-a.sh --sections 1\n' "$runner"
    if [[ -n "$extra_recipe" ]]; then printf '\t%s\n' "$extra_recipe"; fi
  } > "$dir/Makefile"

  local wf=notify-macos
  [[ "$push" == "list" ]] || wf=other
  {
    printf '# 픽스처 목록\n\n'
    printf '문맥\t%s\t%s-required\n' "$wf" "$wf"
    while IFS= read -r g; do
      [[ -n "$g" ]] || continue
      printf '경로\t%s\t%s\n' "$wf" "$g"
    done <<EOF
$globs
EOF
  } > "$dir/scripts/ci-paths.tsv"

  {
    printf 'name: w\n\non:\n  pull_request:\n  push:\n    branches:\n      - master\n'
    printf '\njobs:\n  j:\n    runs-on: macos-latest\n    steps:\n'
    printf '      - uses: actions/checkout@v4\n'
    printf '      - run: brew install yq\n'
    if [[ -n "$runline" && "$wrap" == "wrap" ]]; then
      printf '      - run: |\n          . scripts/step-arm.sh\n          . scripts/wf-only.sh\n          %s\n' "$runline"
    elif [[ -n "$runline" ]]; then
      printf '      - run: %s\n' "$runline"
    fi
  } > "$dir/.github/workflows/w.yml"

  (cd "$dir" && git init -q && git add -A) || {
    echo "FAIL: 픽스처 레포를 만들지 못했다: $dir" >&2
    exit 2
  }
}

run_case() {
  # run_case <name> <want-exit> <dir> <expected violations, one `rule|target` per line>
  local name="$1" want="$2" dir="$3" want_v got_v ec case_ok=1
  KEEPSET_ROOT="$dir" KEEPSET_WORKFLOW=.github/workflows/w.yml bash "$LINT" \
    >"$WORK/out" 2>"$WORK/err"
  ec=$?

  case "$name" in
    OK-*)   seen_ok=1 ;;
    FAIL-*) seen_fail=1 ;;
    ERR-*)  seen_err=1 ;;
  esac

  want_v=$(printf '%s\n' "$4" | grep -v '^$' | sort -u)
  got_v=$(sed -n 's#^FAIL: \[\([^]]*\)\] \([^ ]*\) — .*$#\1|\2#p' "$WORK/err" | sort -u)
  observed_ids=$(printf '%s\n%s\n' "$observed_ids" "$(printf '%s\n' "$got_v" | cut -d'|' -f1)")

  assertions=$((assertions + 1))
  if [[ "$ec" != "$want" ]]; then
    case_ok=0
    echo "FAIL: $name (exit=$ec, expected=$want)" >&2
    sed 's/^/    /' "$WORK/err" >&2
  fi

  assertions=$((assertions + 1))
  if [[ "$got_v" != "$want_v" ]]; then
    case_ok=0
    echo "FAIL: $name (위반 집합이 기대와 다르다)" >&2
    echo "  expected:" >&2
    printf '%s\n' "$want_v" | sed 's/^/    /' >&2
    echo "  actual:" >&2
    printf '%s\n' "$got_v" | sed 's/^/    /' >&2
  fi

  if (( case_ok == 1 )); then
    passed=$((passed + 1))
    echo "PASS: $name (exit=$ec, expected=$want)"
  else
    failures=$((failures + 1))
  fi
}

without() {
  # without <glob> — BASE_GLOBS minus one line.
  printf '%s\n' "$BASE_GLOBS" | grep -vFx "$1"
}

# OK — a kept suite matched only by a directory glob, a sourced file behind a
# `$var/` prefix, and a file literal and a directory literal that justify their
# globs, all read from the list's notify-macos rows.
mk_repo "$WORK/ok" "$BASE_GLOBS" list "$RUN_LINE" "" ""
run_case "OK-glob-match-closure-and-anchor" 0 "$WORK/ok" ""

# FAIL — the kept suite under `pkg/` is no longer matched by anything.
mk_repo "$WORK/deficit-suite" "$(without 'pkg/**')" list "$RUN_LINE" "" ""
run_case "FAIL-deficit-kept-suite" 1 "$WORK/deficit-suite" "부족|pkg/sub/test-b.sh"

# FAIL — the file a kept suite sources is not matched. The suite itself still is,
# which is exactly why the closure has to be followed.
mk_repo "$WORK/deficit-closure" "$(without 'scripts/lib.sh')" list "$RUN_LINE" "" ""
run_case "FAIL-deficit-sourced-file" 1 "$WORK/deficit-closure" "부족|scripts/lib.sh"

# FAIL — a glob whose only match nothing on the leg runs, sources or names.
mk_repo "$WORK/surplus" "$BASE_GLOBS
docs-x/unused.sh" list "$RUN_LINE" "" ""
run_case "FAIL-surplus-unreferenced" 1 "$WORK/surplus" "잉여|docs-x/unused.sh"

# FAIL — a glob that matches no tracked file at all.
mk_repo "$WORK/dead" "$BASE_GLOBS
nowhere/**" list "$RUN_LINE" "" ""
run_case "FAIL-dead-glob" 1 "$WORK/dead" "죽은 글로브|nowhere/**"

# FAIL — `*` does not cross `/`, so `pkg/*` covers nothing under `pkg/sub/`.
# A matcher that let it cross would report this tree clean.
mk_repo "$WORK/star" "$(without 'pkg/**')
pkg/*" list "$RUN_LINE" "" ""
run_case "FAIL-star-stays-in-segment" 1 "$WORK/star" "부족|pkg/sub/test-b.sh
죽은 글로브|pkg/*"

# FAIL — a recipe runs a path that is not a tracked file.
mk_repo "$WORK/untracked" "$BASE_GLOBS" list "$RUN_LINE" "" " scripts/missing.sh"
run_case "FAIL-untracked-recipe-path" 1 "$WORK/untracked" "실행 집합|scripts/missing.sh"

# ERR — no `run: make` line, so there is no execution side to compare.
mk_repo "$WORK/nomake" "$BASE_GLOBS" list "" "" ""
run_case "ERR-no-make-line" 2 "$WORK/nomake" ""

# ERR — a recipe line that is not `bash <path>`; the lint cannot say what it runs.
mk_repo "$WORK/shape" "$BASE_GLOBS" list "$RUN_LINE" "echo not-a-suite" ""
run_case "ERR-unreadable-recipe-line" 2 "$WORK/shape" ""

# ERR — the list carries no notify-macos row, so there is no filter to compare.
mk_repo "$WORK/nopaths" "$BASE_GLOBS" none "$RUN_LINE" "" ""
run_case "ERR-list-without-notify-macos-rows" 2 "$WORK/nopaths" ""

# ERR — the last word of the `make` line is a flag, not a target.
mk_repo "$WORK/notarget" "$BASE_GLOBS" list 'make -k' "" ""
run_case "ERR-make-line-without-target" 2 "$WORK/notarget" ""

# --- the per-suite wrapper form ---------------------------------------------
# `bash scripts/suite-guard.sh <path> [args…]` runs both files: the suite under
# the wrapper is still the suite, and the wrapper itself has to be covered.

WRAP_GLOBS="$BASE_GLOBS
scripts/suite-guard.sh
scripts/step-arm.sh"

# OK — the suite under the wrapper is read as the suite, the wrapper counts as
# run, and the sourced arming file is kept because the suite names its path.
mk_repo "$WORK/wrap-ok" "$WRAP_GLOBS" list "$RUN_LINE" "" "" wrap
run_case "OK-wrapper-reads-suite-and-wrapper" 0 "$WORK/wrap-ok" ""

# FAIL — the wrapper runs on every recipe, so a filter without it is short.
mk_repo "$WORK/wrap-deficit" "$(printf '%s\n' "$WRAP_GLOBS" | grep -vFx 'scripts/suite-guard.sh')" \
  list "$RUN_LINE" "" "" wrap
run_case "FAIL-wrapper-deficit-wrapper" 1 "$WORK/wrap-deficit" "부족|scripts/suite-guard.sh"

# FAIL — the path after the wrapper is the suite, and it is still required.
mk_repo "$WORK/wrap-suite" "$(printf '%s\n' "$WRAP_GLOBS" | grep -vFx 'pkg/**')" \
  list "$RUN_LINE" "" "" wrap
run_case "FAIL-wrapper-deficit-suite" 1 "$WORK/wrap-suite" "부족|pkg/sub/test-b.sh"

# FAIL — a file only the workflow's `run:` block names justifies nothing: the
# surplus rule is unchanged under the wrapper.
mk_repo "$WORK/wrap-wfonly" "$WRAP_GLOBS
scripts/wf-only.sh" list "$RUN_LINE" "" "" wrap
run_case "FAIL-wrapper-workflow-only-surplus" 1 "$WORK/wrap-wfonly" "잉여|scripts/wf-only.sh"

# ERR — the wrapper with no suite after it says nothing about what runs.
mk_repo "$WORK/wrap-bare" "$WRAP_GLOBS" list "$RUN_LINE" "bash scripts/suite-guard.sh" "" wrap
run_case "ERR-wrapper-without-suite" 2 "$WORK/wrap-bare" ""

# ERR — a recipe that is neither the wrapped form nor `bash <path>`.
mk_repo "$WORK/wrap-shape" "$WRAP_GLOBS" list "$RUN_LINE" "sh scripts/test-a.sh" "" wrap
run_case "ERR-wrapper-other-shape" 2 "$WORK/wrap-shape" ""

# --- sweep-wide checks ------------------------------------------------------

if (( seen_ok == 0 )) || (( seen_fail == 0 )) || (( seen_err == 0 )); then
  echo "FAIL: 클래스 커버리지 — OK=$seen_ok FAIL=$seen_fail ERR=$seen_err, 세 팔이 전부 취해져야 한다" >&2
  failures=$((failures + 1))
fi

declared_ids=$(grep -oE 'viol "[^"]+"' "$LINT" | sed -E 's/^viol "//; s/"$//' | sort -u)
observed_ids=$(printf '%s\n' "$observed_ids" | grep -v '^$' | sort -u)
assertions=$((assertions + 1))
if [[ -z "$declared_ids" ]]; then
  echo "FAIL: 방출 커버리지 — 린트에서 viol 호출을 하나도 읽지 못했다" >&2
  failures=$((failures + 1))
else
  unobserved=$(comm -23 <(printf '%s\n' "$declared_ids") <(printf '%s\n' "$observed_ids"))
  if [[ -n "$unobserved" ]]; then
    echo "FAIL: 방출 커버리지 — 어느 사례에서도 관측되지 않은 규칙이 있다:" >&2
    printf '%s\n' "$unobserved" | sed 's/^/  /' >&2
    failures=$((failures + 1))
  fi
fi

if (( assertions < ASSERTION_FLOOR )); then
  echo "FAIL: 실행된 단언이 $assertions 개로 하한 $ASSERTION_FLOOR 미만이다 — 사례 순회가 무너졌다" >&2
  failures=$((failures + 1))
fi

printf 'test-lint-macos-keepset-paths: %d passed, %d failed, %d assertions\n' \
  "$passed" "$failures" "$assertions"

if (( failures > 0 )); then
  exit 1
fi
exit 0
