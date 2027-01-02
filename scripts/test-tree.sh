#!/usr/bin/env bash
# Build the tree CI tests, and test it outside the working tree.
#
# CI DOES NOT TEST THE BRANCH HEAD. For a pull request it checks out the merge
# of the head into the base branch as the base stood when the run started, so a
# section the base added can change what an untouched section of the branch
# sees. This file builds that same tree locally: a merge commit in a throwaway
# shared clone of the repository's own object store, made from a base sha and a
# head sha, with the parents in GitHub's order (base, head).
#
# Sourced, it is a library for scripts/check-push.sh. Run, it is a CLI with two
# commands for reproducing a CI failure and one for judging a check-push
# failure, declared as separate acts:
#
#   bash scripts/test-tree.sh ci-base --run <id> --repo <owner/name> [--job <id>]
#       network read only (gh GET), writes no file: reads the failed job's log,
#       prints the base, head, merge and tree CI used, the job's section and
#       goal lists, and the repro line to run next.
#   bash scripts/test-tree.sh repro --base <40> --head <40> --expect <40tree>
#                                   [--sections <ids>] [--goals <goals>]
#       offline: builds the merged tree, refuses it unless it is <tree>, runs
#       the items on it, runs sections that passed there once more in one
#       job-pool lane, then runs the items on the head alone, and names the
#       verdict (`환경 차이` when only the lane failed). Before it names
#       `브랜치 결함` it runs the failed items on the base and splits them into
#       `기존 결함` (the base fails them too) and `브랜치 결함`.
#   bash scripts/test-tree.sh base-verdict --base <40> --head <40> --expect <40tree>
#                                   [--sections <ids>] [--goals <goals>] [--jobs <n>]
#       offline: the cause line check-push prints after a failed merged or
#       ancestor run. It builds the tree, refuses it unless it is <tree>, runs
#       nothing on it — check-push already failed those items there — and runs
#       the items on the base alone in the job pool, <n> at a time (default 4),
#       to name each one `기존 결함` or `브랜치 결함`.
#       With --unrelated, which check-push calls itself, it says whether the
#       base fails each item the same way. It then also takes the failed serial
#       steps (--steps), the directory check-push kept the failed output in
#       (--head-logs) and an epoch second to stop at (--deadline), runs the
#       steps on both trees, and prints tab-separated lines only:
#         항목 <item> <같은 실패|다른 실패|통과|없음|판정 못 함> <실패|통과|안 함>
#         명령 <step> <a command of it that failed on the tested tree>
#       The last cell is one more run on the tested tree.
#   bash scripts/test-tree.sh --self-test
#
# Nothing here writes a check-push stamp, on any path.
#
# Doubles, read the same way by the library and the CLI (unset in real runs;
# when set they are followed, and their names land in the `대역=` field):
#   CC_TEST_TREE_GATE   the command run instead of the tested tree's
#                       `bash scripts/test-gate.sh` (`--list`, `--sections`,
#                       `--cut-digest`)
#   CC_TEST_TREE_SHARD  the command run instead of the tested tree's
#                       `bash scripts/gate-shard.sh`, with the same arguments,
#                       to cut the lanes
#   CC_TEST_TREE_MAKE   the make for `print-rest-goals` and the goal run
#   CC_TEST_TREE_GH     the gh of `ci-base`
# Two doubles check-push reads in its own process also land in `대역=`:
#   CC_CHECK_PUSH_LOAD_SAMPLE        "<load1> <ncpu>", read instead of sysctl
#   CC_CHECK_PUSH_REQUIRED_CONTEXTS  the base branch's required checks, read
#                                    instead of the gh rules read
#
# repro exit codes: 0 verdict given, 1 unknown item, 2 usage or item syntax,
# 3 the merge conflicts, 4 an object is missing, 5 the tree is not --expect,
# 6 no verdict on the head or the base side. base-verdict: the same 0 to 5,
# 2 also for a --jobs that is not a positive integer, and 6 no verdict on the
# base side. ci-base: 0, 1 a checkout line is missing, 2 usage / job choice /
# gh failure / a value fails the output check, 3 no list.

# The section and goal runs below start fixture suites, and a suite that calls
# the gate family must not reach the user's screen or leave a dashboard server.
CC_CMDS_AUTOPILOT_NOTIFY=0
export CC_CMDS_AUTOPILOT_NOTIFY
CC_CMDS_DASHBOARD=off
export CC_CMDS_DASHBOARD

# Messages name their writer; check-push sets these to its own spelling.
TT_PREFIX="${TT_PREFIX:-test-tree}"
TT_SECVAR="${TT_SECVAR:---sections}"
TT_GOALVAR="${TT_GOALVAR:---goals}"
TT_DIR="${TT_DIR:-}"
TT_WORK="${TT_WORK:-}"

# The job pool. It serves check-push's lane parallelism, through tt_run_items
# once check-push raises TT_JOBS above 1, the repro command's single-lane
# rerun, which calls tt_pool_run itself with TT_JOBS still 1, and the base
# contrast (tt_base_contrast), which calls it itself at whatever TT_JOBS its
# caller set, so the base's failures are known item by item. tt_run_items in
# the repro command runs the items one call each, as CI's old trees and the
# fixtures expect. TT_RECORD is the timing record the lanes merge
# into (empty: none), TT_PROGRESS_SECS the interval of the progress line.
TT_JOBS=1
TT_JOBS_USED=1
TT_RECORD=""
TT_PROGRESS_SECS=60
TT_POOL_PIDS=""
# check-push's stop conditions for the pool. TT_DEADLINE is an epoch second
# (empty: none) and TT_FAIL_FAST 1 stops at the first failure; once either is
# met the pool starts no job and stops the running ones (TERM, then KILL after
# CC_CHECK_PUSH_STOP_GRACE seconds, default 60). TT_FAIL_DRAIN 1 changes what
# the first failure does: the pool still starts no job, but lets the running
# ones end and records them as usual, so a goal that passed keeps its record;
# a deadline met while it drains stops them as above. Every other caller
# leaves all three off, so its pool runs every job to its end. After a pool,
# TT_UNFINISHED_SECTIONS and TT_UNFINISHED_GOALS name what was stopped or never
# started, TT_CUT_GOALS the goals a deadline stopped while they ran, and
# TT_DONE_ITEMS the sections and goals that ended, reused ones included.
#
# TT_NAMED, when it is set (empty counts), is the comma-joined list of the goals
# the caller asked for by name; the pool's other goals were derived by its
# caller, and every lane counts as asked for. Such a pool starts the asked-for
# jobs first, and a draining one still starts those that are left: only the
# derived goals stay unstarted after a failure. Unset, the pool makes no
# difference between its goals.
#
# TT_FAIL_HOOK, when it is not empty, names a function the pool calls with the
# comma-joined items of a failed job before it says `실패 확정`, so a caller
# that is killed while the pool drains has already kept them.
TT_DEADLINE=""
TT_FAIL_FAST=0
TT_FAIL_DRAIN=0
TT_FAIL_HOOK=""
unset TT_NAMED
TT_UNFINISHED_SECTIONS=""
TT_UNFINISHED_GOALS=""
TT_CUT_GOALS=""
TT_DONE_ITEMS=""
# The file the pool keeps the sections and goals that failed last in, so the
# next pool starts them first. Empty (the default, and what every caller but
# check-push's run and items leaves it at) means it is neither read nor
# written. It only moves the order: nothing is skipped, retried or passed by it.
TT_LAST_FAILED=""
TT_LAST_FAILED_MAX_AGE=86400
# The load record. check-push's unattended run exports TT_LOAD_LOG, the cause
# record of the commit it checks, and TT_LOAD_ATTEMPT, the id of its attempt;
# tt_load_sample writes a line only when both are set. TT_LOAD_PHASE is the
# phase the line carries: 본실행 (the value when it is empty), 베이스 for a run
# on the base's tree, 재실행 for a second run on the tested tree. The child
# check-push starts for `base-verdict --unrelated` inherits all three; the
# tested suites get none of them.
#
# TT_HOLD_ITEMS is the comma-joined list of items whose failure a saturated host
# caused, which the base contrast holds back instead of calling a branch defect.
# Only a base-verdict called by hand fills it.
TT_HOLD_ITEMS=""

# The host-wide test slots every job of the pool, and each of the two calls of
# the TT_JOBS 1 path, waits for before it starts (scripts/test-slots.sh).
# shellcheck source=scripts/test-slots.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-slots.sh"

# Proven-input reuse of goal passes (scripts/test-reuse.sh). Off unless the
# caller turns it on, which only check-push's run and items do: TT_REUSE 1,
# TT_REUSE_GDIR the common git directory the records live under,
# TT_REUSE_COMMIT the input HEAD commit and TT_REUSE_BASE the base merged into
# the tested tree (empty: none). The repro and base-verdict commands and the
# base contrast leave it off, since they run items to tell a defect apart; the
# TT_JOBS 1 path never uses it. TT_REUSED collects the item keys a run reused,
# comma-joined. A record whose item called git on its checkout needs the same
# input commit and base, except one whose item only asked where the repository
# is and read objects by full id (`트리전체=git읽기`): it is reused across a new
# HEAD and base when those ids are present or absent in TT_WORK as they were,
# which the judge reads from TR_OBJ_REPO, set to TT_WORK before each judging
# and never exported.
TT_REUSE=0
TT_REUSE_GDIR=""
TT_REUSE_COMMIT=""
TT_REUSE_BASE=""
TT_REUSED=""
# The test-gate sections the job pool reused through lane records, comma-joined.
TT_REUSED_SECTIONS=""
TT_REUSE_LIST=""
TT_IT_DIR=""
TT_IT_REC=0
# shellcheck source=scripts/test-reuse.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-reuse.sh"

# --- small helpers -----------------------------------------------------------

tt_or_none() {
  if [ -n "$1" ]; then printf '%s' "$1"; else printf '없음'; fi
}

tt_is_sha() {
  case "$1" in
    *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

# The double variables that are set, comma-joined, or 없음.
tt_doubles() {
  local n out=""
  for n in CC_CHECK_PUSH_MAKE CC_TEST_TREE_GATE CC_TEST_TREE_SHARD CC_TEST_TREE_MAKE CC_TEST_TREE_GH \
    CC_CHECK_PUSH_LOAD_SAMPLE CC_CHECK_PUSH_REQUIRED_CONTEXTS; do
    if [ -n "${!n:-}" ]; then out="${out:+$out,}$n"; fi
  done
  tt_or_none "$out"
}

# The names the lints, the README generator and the suites take a path or a
# ceiling from, so a fixture can point them at its own tree. A value a caller
# happened to export would point a check of the tested tree somewhere else, and
# CI exports none of them.
TT_SCAN_OVERRIDES="README_PATH SKILLS_DIR FIXTURE_ROOT SCAN_ROOT ORCH_ROOT SKILLS_ROOT HOOKS_ROOT \
LEDGER_ROOT SCENARIO_ROOT POLICY_ROOT SCRIPTS_ROOT KEEPSET_ROOT KEEPSET_WORKFLOW CI_SCOPE_ROOT \
CI_SCOPE_WORKFLOW CM_ROOT STATUSLINE_PINS_ROOT GATE_BANNER_FIELDS_TARGET GATE_FILES HARNESS EMITTER \
SCHEMA_DIR PROMPT_DIR ENTRY_PLAN_SCHEMA LEAD_READ_SET_CEILING BASELINE ROOT"

# Removes from the current shell the variables of this run's callers:
# check-push's own knobs, the doubles, the pipeline and session variables CI
# never has, and the names of TT_SCAN_OVERRIDES. Call it only in a subshell.
tt_unset_callers() {
  local v
  for v in $(compgen -e); do
    case "$v" in
      CHECK_PUSH_*|CC_TEST_TREE_*|CC_CHECK_PUSH_*|CC_PIPELINE_*|CLAUDE*) unset "$v" ;;
      TT_LOAD_LOG|TT_LOAD_ATTEMPT|TT_LOAD_PHASE) unset "$v" ;;
      *) case " $TT_SCAN_OVERRIDES " in *" $v "*) unset "$v" ;; esac ;;
    esac
  done
}

# Runs "$@" with the variables of this run's callers removed.
tt_scrubbed() {
  (
    tt_unset_callers
    exec "$@"
  )
}

# git inside the clone. A GIT_DIR inherited from a hook or a linked worktree
# would otherwise point every command back at the caller's repository.
tt_git() {
  (cd "$TT_WORK" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git "$@")
}

# test-gate of the tested tree (or its double), run in the clone.
tt_gate() {
  local gate="${CC_TEST_TREE_GATE:-}"
  if [ -n "$gate" ]; then
    (cd "$TT_WORK" && tt_scrubbed "$gate" "$@" < /dev/null)
  else
    (cd "$TT_WORK" && tt_scrubbed bash scripts/test-gate.sh "$@" < /dev/null)
  fi
}

# make in the clone, with check-push's own command-line variables kept away
# from the recipes as scripts/rest-shard.sh does.
tt_make() {
  local mk="${CC_TEST_TREE_MAKE:-make}"
  (cd "$TT_WORK" && export MAKEFLAGS='' MFLAGS='' MAKELEVEL='' && tt_scrubbed "$mk" "$@" < /dev/null)
}

# The tested tree's section ids, one per line (first field of `--list`).
tt_list_sections() {
  local out id rest
  out=$(tt_gate --list 2>/dev/null) || return 1
  while read -r id rest; do
    [ -n "$id" ] && printf '%s\n' "$id"
  done <<EOF
$out
EOF
  return 0
}

tt_list_goals() {
  local out g
  out=$(tt_make -s --no-print-directory print-rest-goals 2>/dev/null) || return 1
  while read -r g; do
    [ -n "$g" ] && printf '%s\n' "$g"
  done <<EOF
$out
EOF
  return 0
}

# Syntax of one comma list: every item non-empty and in the item alphabet.
# Sets TT_HINT on failure.
tt_items_syntax() {
  local list="$1" what="$2" rest it re='^[A-Za-z0-9/._-]+$'
  [ -n "$list" ] || return 0
  rest="$list,"
  while [ -n "$rest" ]; do
    it="${rest%%,*}"
    rest="${rest#*,}"
    if [ -z "$it" ]; then
      TT_HINT="$TT_PREFIX: $what 목록 $(printf %q "$list") 에 빈 항목이 있다 — 쉼표로만 구분하고 앞뒤 쉼표를 두지 않는다"
      return 2
    fi
    if ! [[ $it =~ $re ]]; then
      TT_HINT="$TT_PREFIX: $what 항목 $(printf %q "$it") 은 형식이 아니다 — 영문자·숫자와 / . _ - 만 쓴다"
      return 2
    fi
  done
  return 0
}

# Prints the items of the comma list $1 that are lines of $2, in $2's order.
tt_keep_in_order() {
  local want=",$1," line
  while read -r line; do
    [ -n "$line" ] || continue
    case "$want" in *",$line,"*) printf '%s\n' "$line" ;; esac
  done <<EOF
$2
EOF
}

# Prints the items of the comma list $1 that are not lines of $2, in $1's order.
tt_missing_from() {
  local rest="$1," it hay="
$2
"
  [ -n "$1" ] || return 0
  while [ -n "$rest" ]; do
    it="${rest%%,*}"
    rest="${rest#*,}"
    case "$hay" in *"
$it
"*) ;; *) printf '%s\n' "$it" ;; esac
  done
}

tt_join() {
  local out="" line
  while read -r line; do
    [ -n "$line" ] && out="${out:+$out,}$line"
  done <<EOF
$1
EOF
  printf '%s' "$out"
}

# --- library -----------------------------------------------------------------

# The base sha from this worktree's FETCH_HEAD, when a fetch of <branch> from
# origin wrote it in the last ten minutes. The credential part of either URL is
# dropped before the comparison and never printed.
tt_url_norm() {
  local u="$1" scheme rest auth path
  case "$u" in
    *://*)
      scheme="${u%%://*}"
      rest="${u#*://}"
      auth="${rest%%/*}"
      path="${rest#"$auth"}"
      auth="${auth##*@}"
      u="$scheme://$auth$path"
      ;;
    *)
      rest="${u%%:*}"
      case "$rest" in *@*) u="${u#*@}" ;; esac
      ;;
  esac
  while [ "${u%/}" != "$u" ]; do u="${u%/}"; done
  u="${u%.git}"
  while [ "${u%/}" != "$u" ]; do u="${u%/}"; done
  printf '%s' "$u"
}

# tt_base_from_fetch_head <branch> [quiet] — 0 sets TT_BASE and TT_FETCH, 2 is a
# malformed branch name, 4 is no usable line. A 4 leaves its reason in
# TT_FH_WHY and, with `quiet`, prints nothing; any other end empties TT_FH_WHY.
tt_base_from_fetch_head() {
  local b="$1" quiet="${2:-}" gd fh origin line sha rest nfm desc url why="" found=""
  TT_BASE=""
  TT_FETCH="없음"
  TT_FH_WHY=""
  if ! git check-ref-format --branch "$b" > /dev/null 2>&1; then
    printf '%s: 베이스 브랜치 %s 는 브랜치 이름 형식이 아니다\n' "$TT_PREFIX" "$(printf %q "$b")" >&2
    return 2
  fi
  gd=$(git rev-parse --git-dir 2>/dev/null) || gd=""
  fh="$gd/FETCH_HEAD"
  origin=$(git remote get-url origin 2>/dev/null) || origin=""
  origin=$(tt_url_norm "$origin")
  if [ -z "$gd" ] || [ ! -f "$fh" ]; then
    why="FETCH_HEAD 없음"
  elif [ -z "$(find "$fh" -mmin -10 2>/dev/null)" ]; then
    why="FETCH_HEAD 가 10분보다 오래됨"
  else
    why="브랜치 $b 의 줄 없음"
    while IFS= read -r line || [ -n "$line" ]; do
      sha="${line%%$'\t'*}"
      rest="${line#*$'\t'}"
      [ "$rest" != "$line" ] || continue
      nfm="${rest%%$'\t'*}"
      desc="${rest#*$'\t'}"
      [ "$desc" != "$rest" ] || continue
      tt_is_sha "$sha" || continue
      case "$nfm" in ''|not-for-merge) ;; *) continue ;; esac
      case "$desc" in "branch '$b' of "*) ;; *) continue ;; esac
      url="${desc#"branch '$b' of "}"
      if [ -n "$origin" ] && [ "$(tt_url_norm "$url")" = "$origin" ]; then
        found="$sha"
        break
      fi
      why="브랜치 $b 의 줄이 origin 과 다른 URL 에서 왔음"
    done < "$fh"
  fi
  if [ -z "$found" ]; then
    TT_FH_WHY="$why"
    [ "$quiet" = quiet ] && return 4
    printf '%s: 베이스 %s 를 이 워크트리에서 10분 안에 받지 않았다 — 먼저 git fetch --no-tags --refmap= origin refs/heads/%s (게이트 --surface 읽기 --reach 협업)\n' "$TT_PREFIX" "$b" "$b" >&2
    printf '%s: (사유: %s)\n' "$TT_PREFIX" "$why" >&2
    return 4
  fi
  TT_BASE="$found"
  TT_FETCH=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  return 0
}

# Fetch the base branch <b> from origin into this directory's FETCH_HEAD, the
# same fetch the refusal above asks for. --refmap= keeps every tracking ref
# where it is: what it writes is this worktree's FETCH_HEAD and objects. No
# prompt can block it. 0 on success, 2 for a malformed branch name, 4 with one
# line naming git's exit code when the fetch fails.
tt_fetch_base() {
  local b="$1" rc=0
  if ! git check-ref-format --branch "$b" > /dev/null 2>&1; then
    printf '%s: 베이스 브랜치 %s 는 브랜치 이름 형식이 아니다\n' "$TT_PREFIX" "$(printf %q "$b")" >&2
    return 2
  fi
  GIT_TERMINAL_PROMPT=0 git fetch --quiet --no-tags --refmap= origin "refs/heads/$b" < /dev/null || rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s: 베이스 %s 를 다시 받지 못했다 — git fetch 종료 %s\n' "$TT_PREFIX" "$b" "$rc" >&2
    return 4
  fi
  return 0
}

# A shared, unchecked-out clone of the current repository's common git
# directory. No trap: bash keeps one EXIT trap, and it belongs to the caller.
tt_clone() {
  local gd
  TT_DIR=""
  TT_WORK=""
  gd=$(git rev-parse --git-common-dir 2>/dev/null) && gd=$(cd "$gd" 2>/dev/null && pwd) || {
    printf '%s: 공통 git 디렉터리를 읽지 못했다\n' "$TT_PREFIX" >&2
    return 2
  }
  TT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/cc-test-tree.XXXXXX") || {
    TT_DIR=""
    printf '%s: 임시 디렉터리를 만들지 못했다\n' "$TT_PREFIX" >&2
    return 2
  }
  TT_WORK="$TT_DIR/tree"
  if ! env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git clone --quiet --shared --no-checkout "$gd" "$TT_WORK" < /dev/null; then
    printf '%s: 임시 복제에 실패했다\n' "$TT_PREFIX" >&2
    return 2
  fi
  return 0
}

# 0 while process $1 runs; a zombie counts as ended.
tt_pid_alive() {
  local s
  s=$(ps -o stat= -p "$1" 2>/dev/null) || return 1
  case "$s" in ''|*Z*) return 1 ;; esac
  return 0
}

# The processes $@ and every descendant of theirs, space-separated.
tt_pid_tree() {
  ps -A -o pid= -o ppid= 2>/dev/null | awk -v roots="$*" '
    BEGIN { n = split(roots, r, " "); for (i = 1; i <= n; i++) s[r[i]] = 1 }
    { pp[$1] = $2 }
    END {
      do { c = 0; for (p in pp) if (!(p in s) && (pp[p] in s)) { s[p] = 1; c = 1 } } while (c)
      for (p in s) printf "%s ", p
    }'
}

# The grace in whole seconds a stopped job gets between TERM and KILL.
tt_stop_grace() {
  case "${CC_CHECK_PUSH_STOP_GRACE:-}" in
    ''|*[!0-9]*) printf '60' ;;
    *) printf '%s' "$CC_CHECK_PUSH_STOP_GRACE" ;;
  esac
}

# Stops the jobs $2... of this shell: TERM to each (a job shell passes it on to
# its command), up to $1 seconds for them to end, then KILL to whatever is
# still alive of them and of the descendants they had when the stop began.
# The caller waits for the jobs.
tt_pool_stop() {
  local grace="$1" snap p t=0 live
  shift
  [ "$#" -gt 0 ] || return 0
  snap=$(tt_pid_tree "$@")
  for p in "$@"; do kill -TERM "$p" 2>/dev/null; done
  while :; do
    live=""
    for p in "$@"; do tt_pid_alive "$p" && live="$live $p"; done
    [ -n "$live" ] && [ "$t" -lt "$grace" ] || break
    sleep 1
    t=$((t + 1))
  done
  for p in $snap ${live:+$(tt_pid_tree $live)}; do
    tt_pid_alive "$p" && kill -KILL "$p" 2>/dev/null
  done
  return 0
}

tt_cleanup() {
  local p
  if [ -n "${TT_POOL_PIDS:-}" ]; then
    # shellcheck disable=SC2086
    tt_pool_stop "$(tt_stop_grace)" $TT_POOL_PIDS
    for p in $TT_POOL_PIDS; do wait "$p" 2>/dev/null; done
    TT_POOL_PIDS=""
  fi
  ts_release_mine
  if [ -n "${TT_DIR:-}" ]; then
    rm -rf "$TT_DIR"
    TT_DIR=""
    TT_WORK=""
  fi
  return 0
}

# Builds the tree to test from <base> and <head> and checks it out in the clone.
tt_build() {
  local base="$1" head="$2" out rc line paths=""
  TT_OUTCOME=""
  TT_TREE=""
  TT_COMMIT=""
  TT_CONFLICTS=""
  TT_MISSING_OBJ=""
  for line in "$base" "$head"; do
    if ! tt_git cat-file -e "$line^{commit}" 2>/dev/null; then
      TT_MISSING_OBJ="$line"
      return 4
    fi
  done
  base=$(tt_git rev-parse --verify --quiet "$base^{commit}") || return 2
  head=$(tt_git rev-parse --verify --quiet "$head^{commit}") || return 2
  if tt_git merge-base --is-ancestor "$base" "$head"; then
    TT_OUTCOME="조상"
    TT_COMMIT="$head"
    TT_TREE=$(tt_git rev-parse --verify --quiet "$head^{tree}") || return 2
    tt_git checkout --quiet --detach "$head" || return 2
    return 0
  fi
  out=$(tt_git merge-tree --write-tree --name-only --no-messages "$base" "$head" < /dev/null 2>/dev/null)
  rc=$?
  case "$rc" in
    0)
      TT_TREE="${out%%$'\n'*}"
      tt_is_sha "$TT_TREE" || return 2
      TT_COMMIT=$(tt_git -c user.name=test-tree -c user.email=test-tree@invalid -c commit.gpgsign=false commit-tree -m test-tree "$TT_TREE" -p "$base" -p "$head" < /dev/null) || return 2
      tt_git checkout --quiet --detach "$TT_COMMIT" || return 2
      TT_OUTCOME="합침"
      ;;
    1)
      local names=""
      case "$out" in *$'\n'*) names="${out#*$'\n'}" ;; esac
      while IFS= read -r line; do
        [ -n "$line" ] || continue
        case ",$paths," in *",$line,"*) ;; *) paths="${paths:+$paths,}$line" ;; esac
      done <<EOF
$names
EOF
      TT_CONFLICTS="$paths"
      TT_OUTCOME="충돌"
      TT_COMMIT="$head"
      TT_TREE=$(tt_git rev-parse --verify --quiet "$head^{tree}") || return 2
      tt_git checkout --quiet --detach "$head" || return 2
      ;;
    *)
      return 2
      ;;
  esac
  return 0
}

# Checks <rev> out over whatever an earlier run left in the clone.
tt_checkout() {
  tt_git checkout --quiet --force --detach "$1" > /dev/null 2>&1 || return 2
  tt_git clean -ffdxq > /dev/null 2>&1 || return 2
  return 0
}

# Strict membership of both lists in the checked-out tree. Sets TT_MISSING (the
# unknown items), TT_HINT (the messages) and, on success, TT_SECTIONS in the
# tree's file order and TT_GOALS as given.
tt_check_items() {
  local secs="$1" goals="$2" slist="" glist="" have_s=0 have_g=0 it miss hint=""
  TT_MISSING=""
  TT_HINT=""
  TT_SECTIONS=""
  TT_GOALS=""
  tt_items_syntax "$secs" "절" || return 2
  tt_items_syntax "$goals" "목표" || return 2
  if [ -n "$secs" ]; then
    if ! slist=$(tt_list_sections); then
      TT_MISSING="$secs"
      TT_HINT="$TT_PREFIX: 목록 불가 — 이 트리의 test-gate.sh 로 절을 나열할 수 없다"
      return 1
    fi
    have_s=1
  fi
  if [ -n "$goals" ]; then
    if ! glist=$(tt_list_goals); then
      TT_MISSING="$goals"
      TT_HINT="$TT_PREFIX: 목록 불가 — 이 트리의 Makefile 로 목표를 나열할 수 없다"
      return 1
    fi
    have_g=1
  fi
  miss=$(tt_missing_from "$secs" "$slist")
  if [ -n "$miss" ] && [ "$have_g" = 0 ]; then
    glist=$(tt_list_goals) && have_g=1
  fi
  while read -r it; do
    [ -n "$it" ] || continue
    TT_MISSING="${TT_MISSING:+$TT_MISSING,}$it"
    case "
$glist
" in
      *"
$it
"*) hint="${hint}$TT_PREFIX: 절 $it 은 없다 — REST 목표이므로 $TT_GOALVAR 로 준다
" ;;
      *) hint="${hint}$TT_PREFIX: 모르는 절 $it
" ;;
    esac
  done <<EOF
$miss
EOF
  miss=$(tt_missing_from "$goals" "$glist")
  if [ -n "$miss" ] && [ "$have_s" = 0 ]; then
    slist=$(tt_list_sections) && have_s=1
  fi
  while read -r it; do
    [ -n "$it" ] || continue
    TT_MISSING="${TT_MISSING:+$TT_MISSING,}$it"
    if case "
$glist
" in *"
run/$it
"*) true ;; *) false ;; esac; then
      hint="${hint}$TT_PREFIX: 목표 $it 는 없다 — run/$it 를 뜻했다면 그 이름을 쓴다
"
    elif case "
$slist
" in *"
$it
"*) true ;; *) false ;; esac; then
      hint="${hint}$TT_PREFIX: 목표 $it 는 없다 — test-gate 절 id 이므로 $TT_SECVAR 로 준다
"
    else
      hint="${hint}$TT_PREFIX: 모르는 목표 $it
"
    fi
  done <<EOF
$miss
EOF
  if [ -n "$TT_MISSING" ]; then
    TT_HINT="${hint%$'\n'}"
    return 1
  fi
  TT_SECTIONS=$(tt_join "$(tt_keep_in_order "$secs" "$slist")")
  TT_GOALS="$goals"
  return 0
}

# The items the tree checked out now (the head or the base) can name, in
# TT_KEEP_SECTIONS and TT_KEEP_GOALS; the rest in TT_DROPPED. 1 when it cannot
# list them, 6 when nothing is left.
tt_tree_filter() {
  local secs="$1" goals="$2" slist="" glist="" dropped
  TT_KEEP_SECTIONS=""
  TT_KEEP_GOALS=""
  TT_DROPPED=""
  if [ -n "$secs" ]; then
    slist=$(tt_list_sections) || return 1
  fi
  if [ -n "$goals" ]; then
    glist=$(tt_list_goals) || return 1
  fi
  TT_KEEP_SECTIONS=$(tt_join "$(tt_keep_in_order "$secs" "$slist")")
  TT_KEEP_GOALS=$(tt_join "$(tt_keep_in_order "$goals" "$glist")")
  dropped="$(tt_missing_from "$secs" "$slist")
$(tt_missing_from "$goals" "$glist")"
  TT_DROPPED=$(tt_join "$dropped")
  if [ -z "$TT_KEEP_SECTIONS" ] && [ -z "$TT_KEEP_GOALS" ]; then
    return 6
  fi
  return 0
}

# Decides the slot store for this process: a private one under TT_DIR while a
# double stands, so a self-test never waits on or writes to the host's store.
tt_slots_init() {
  local priv=""
  if [ "$(tt_doubles)" != 없음 ] && [ -n "${TT_DIR:-}" ]; then priv="$TT_DIR/slots"; fi
  ts_init "$priv"
}

# THE HOST'S LOAD, read once with the formula of the orchestrator's
# fleet_host_block: one `sysctl -n vm.loadavg hw.ncpu` call, whose two non-empty
# lines are `{ <load1> <load5> <load15> }` and the core count, gives load1 x 1000
# rounded to an integer, divided by the cores and floored. Where that call
# fails — a Linux host, such as a check-push remote — /proc/loadavg and the
# online core count give the same two lines (tt_load_proc).
# CC_CHECK_PUSH_LOAD_SAMPLE="<load1> <ncpu>" stands in for the call. Sets
# TT_LOAD_PERMILLE, or leaves it empty and says why in TT_LOAD_WHY.
tt_load_proc() {
  # tt_load_proc <loadavg file> — prints `{ <load1> 0.00 0.00 }` and the core
  # count from a /proc/loadavg-shaped file; 1 when either cannot be read.
  local a rest n
  [ -r "$1" ] || return 1
  read -r a rest < "$1" || return 1
  n=$(getconf _NPROCESSORS_ONLN 2>/dev/null) || return 1
  printf '{ %s 0.00 0.00 }\n%s\n' "$a" "$n"
}

tt_load_read() {
  local out="" a b rest l1="" l2="" ln int frac milli num='[0-9]+(\.[0-9]+)?'
  TT_LOAD_PERMILLE=""
  TT_LOAD_WHY=""
  if [ -n "${CC_CHECK_PUSH_LOAD_SAMPLE:-}" ]; then
    read -r a b rest <<EOF
$CC_CHECK_PUSH_LOAD_SAMPLE
EOF
    out=$(printf '{ %s 0.00 0.00 }\n%s\n' "$a" "$b")
  elif ! out=$(sysctl -n vm.loadavg hw.ncpu 2>/dev/null) && ! out=$(tt_load_proc /proc/loadavg); then
    TT_LOAD_WHY="sysctl -n vm.loadavg hw.ncpu 도 /proc/loadavg 도 읽지 못했다"
    return 0
  fi
  while IFS= read -r ln; do
    case "$ln" in *[![:space:]]*) ;; *) continue ;; esac
    if [ -z "$l1" ]; then l1="$ln"; elif [ -z "$l2" ]; then l2="$ln"; else l1=""; break; fi
  done <<EOF
$out
EOF
  if [ -z "$l1" ] || [ -z "$l2" ] \
    || ! [[ "$l1" =~ ^[[:space:]]*\{[[:space:]]*($num)[[:space:]]+$num[[:space:]]+$num[[:space:]]*\}[[:space:]]*$ ]]; then
    TT_LOAD_WHY="부하 표본이 두 줄 { <load1> <load5> <load15> } 와 코어 수의 꼴이 아니다"
    return 0
  fi
  a="${BASH_REMATCH[1]}"
  l2="${l2//[[:space:]]/}"
  case "$l2" in ''|*[!0-9]*) TT_LOAD_WHY="코어 수가 정수가 아니다"; return 0 ;; esac
  int="${a%%.*}"
  frac=""
  [ "$int" = "$a" ] || frac="${a#*.}"
  if [ "${#int}" -gt 9 ] || [ "${#l2}" -gt 9 ] || [ "$((10#$l2))" = 0 ]; then
    TT_LOAD_WHY="코어 수가 0 이거나 표본 값이 너무 크다"
    return 0
  fi
  # load1 x 1000 rounded half up from the fourth decimal on, as jq's round does
  # for a non-negative number.
  milli=$((10#$int * 1000))
  if [ "${#frac}" -le 3 ]; then
    frac="${frac}000"
    milli=$((milli + 10#${frac:0:3}))
  else
    milli=$((milli + 10#${frac:0:3}))
    [ "${frac:3:1}" -lt 5 ] || milli=$((milli + 1))
  fi
  TT_LOAD_PERMILLE=$((milli / 10#$l2))
}

# Reads the load once and judges it against CHECK_PUSH_SATURATION_PERMILLE
# (1500 when unset or not a number): sets TT_LOAD_PERMILLE, TT_LOAD_WHY and
# TT_LOAD_STATE, one of 포화, 자리부족, 비포화 and 미상 (a load that could not be
# read). With TT_LOAD_LOG and TT_LOAD_ATTEMPT set it also appends to the record:
#   tt_load_sample 시작             before a step that runs outside the pool
#   tt_load_sample 진행 [1]         from the pool; 1 says it waits for a test
#                                   slot and runs no job, so a host that is not
#                                   saturated reads 자리부족
#   tt_load_sample 실패 <items> <t0>
#                                   right after a failure: one 실패 line for each
#                                   of the comma-joined items, which ran from t0
# Every line is one write, so the lines of two processes never mix.
tt_load_sample() {
  local at="$1" thr="${CHECK_PUSH_SATURATION_PERMILLE:-1500}" now items it val
  case "$thr" in ''|*[!0-9]*) thr=1500 ;; esac
  [ "${#thr}" -le 9 ] || thr=999999999
  tt_load_read
  if [ -z "$TT_LOAD_PERMILLE" ]; then
    TT_LOAD_STATE="미상"
  elif [ "$TT_LOAD_PERMILLE" -ge "$((10#$thr))" ]; then
    TT_LOAD_STATE="포화"
  elif [ "$at" = 진행 ] && [ "${2:-0}" = 1 ]; then
    TT_LOAD_STATE="자리부족"
  else
    TT_LOAD_STATE="비포화"
  fi
  [ -n "${TT_LOAD_LOG:-}" ] && [ -n "${TT_LOAD_ATTEMPT:-}" ] || return 0
  now=$(date +%s)
  val="${TT_LOAD_PERMILLE:--}"
  if [ "$at" != 실패 ]; then
    printf '샘플\t%s\t%s\t%s\t%s\t%s\t%s\n' "$TT_LOAD_ATTEMPT" "$now" "$at" "$val" "$TT_LOAD_STATE" \
      "${TT_LOAD_PHASE:-본실행}" >>"$TT_LOAD_LOG" 2>/dev/null
    return 0
  fi
  items="$2,"
  while [ -n "$items" ]; do
    it="${items%%,*}"
    items="${items#*,}"
    [ -n "$it" ] || continue
    printf '실패\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$TT_LOAD_ATTEMPT" "$now" "$it" "$3" "$val" "$TT_LOAD_STATE" \
      "${TT_LOAD_PHASE:-본실행}" >>"$TT_LOAD_LOG" 2>/dev/null
  done
  return 0
}

# One call of the TT_JOBS 1 path, made once it has its slot: samples the load,
# runs the rest of the arguments, and on a failure writes a 실패 line for every
# item of $1, since the call does not say which of them failed or when.
tt_items_call() {
  local items="$1" t0 rc
  shift
  tt_load_sample 시작
  t0=$(date +%s)
  "$@"
  rc=$?
  [ "$rc" = 0 ] || tt_load_sample 실패 "$items" "$t0"
  return "$rc"
}

# Runs "$@" in a slot of weight 1 named $1, unmeasured. Holding a slot, or
# started without one at the wait cap, the command runs in a subshell that
# passes CC_TEST_SLOT_HELD=1 on; with slots off or nested it runs as it did
# before slots.
tt_slot_run() {
  local name="$1" got rc
  shift
  tt_slots_init
  ts_slot_wait "$name" ""
  got="$TS_GOT"
  if [ "$TS_MODE" = held ] || [ "$TS_MODE" = free ]; then
    (
      CC_TEST_SLOT_HELD=1
      export CC_TEST_SLOT_HELD
      "$@"
    )
    rc=$?
  else
    "$@"
    rc=$?
  fi
  ts_release "$got"
  return "$rc"
}

# With TT_JOBS 1: one test-gate call for every section, then one make for every
# goal, each in a slot of weight 1. The failure names the whole list, because
# the list is what failed. Above 1 the items go to the job pool below.
tt_run_items() {
  local secs="$1" goals="$2" rc
  TT_FAILED=""
  TT_JOBS_USED=1
  TT_UNFINISHED_SECTIONS=""
  TT_UNFINISHED_GOALS=""
  TT_CUT_GOALS=""
  TT_DONE_ITEMS=""
  if [ "${TT_JOBS:-1}" -gt 1 ]; then
    tt_pool_run "$secs" "$goals"
    return $?
  fi
  if [ -n "$secs" ]; then
    tt_slot_run "절 $secs" tt_items_call "$secs" tt_gate --sections "$secs"
    rc=$?
    if [ "$rc" != 0 ]; then
      TT_FAILED="절=$secs"
      return "$rc"
    fi
  fi
  if [ -n "$goals" ]; then
    local words=() rest="$goals,"
    while [ -n "$rest" ]; do
      words+=("${rest%%,*}")
      rest="${rest#*,}"
    done
    tt_slot_run "목표 $goals" tt_items_call "$goals" tt_make --no-print-directory "${words[@]}"
    rc=$?
    if [ "$rc" != 0 ]; then
      TT_FAILED="목표=$goals"
      return "$rc"
    fi
  fi
  return 0
}

# --- item checkouts and reuse ----------------------------------------------------
#
# An item that may be recorded runs in a checkout of its own under
# $TT_DIR/items/<id>/, so what it reads is its own; the side files of
# scripts/test-reuse.sh sit next to it as items/<id>.*. The checkout, its
# baseline and the canary are made before the item waits for its slots, and
# the read set is collected after it gave them back, so neither counts in the
# slot's wall seconds or the goal's recorded time. Any step that fails leaves
# the item to run in the shared clone as before, unrecorded.

tt_reuse_on() {
  [ "${TT_REUSE:-0}" = 1 ] && [ -n "$TT_REUSE_GDIR" ] && [ -n "${TT_COMMIT:-}" ] && [ -n "${TT_TREE:-}" ]
}

# Sets TT_REUSE_LIST to the tracked listing of the tested tree, made once per
# tree; the file is empty when the listing failed.
tt_reuse_list() {
  TT_REUSE_LIST="$TT_DIR/reuse-list.$TT_TREE"
  [ -e "$TT_REUSE_LIST" ] || tr_list "$TT_WORK" "$TT_COMMIT" "$TT_REUSE_LIST" || : > "$TT_REUSE_LIST"
}

# A shared, unchecked-out clone of the clone at $1 with the tested commit
# checked out. The clone, not the common git directory, is the source: a
# merged tree and its commit exist only in the clone's object store.
tt_item_checkout() {
  (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
    git clone --quiet --shared --no-checkout "$TT_WORK" "$1" < /dev/null > /dev/null 2>&1 \
      && cd "$1" && git checkout --quiet --detach "$TT_COMMIT" < /dev/null > /dev/null 2>&1 \
      && git config core.trustctime false && git config core.checkStat minimal
  )
}

# The tail of a reuse line for how $1 the judge let the pass through: empty
# for `같음`, `, 릴리스 차이` for the release relation.
tt_reuse_how() {
  case "$1" in 릴리스\ 차이) printf ', 릴리스 차이' ;; esac
}

# 0 when item key $1 may skip its run: prints the reuse line and adds the key
# to TT_REUSED.
tt_item_reuse() {
  local key="$1" hit h e how
  tt_reuse_on || return 1
  tt_reuse_list
  TR_OBJ_REPO="$TT_WORK"
  hit=$(tr_reuse_find "$TT_REUSE_GDIR" "$key" "$TT_TREE" "$TT_REUSE_COMMIT" "$TT_REUSE_BASE" "$(tt_doubles)" "$TT_REUSE_LIST") || return 1
  IFS=$'\t' read -r h e how <<EOF
$hit
EOF
  printf '%s: 재사용 %s ← %s (%s%s)\n' "$TT_PREFIX" "$key" "$h" "$e" "$(tt_reuse_how "$how")" >&2
  TT_REUSED="${TT_REUSED:+$TT_REUSED,}$key"
  return 0
}

# Prints the sections of $1 and the goals of $2 (comma lists) a pass record
# would let skip their run, one per line as `절 <id>` or `목표 <goal>`, with
# the same judgments as the lane reuse of tt_pool_run and tt_item_reuse. It
# prints no reuse line and leaves TT_REUSED and TT_REUSED_SECTIONS alone.
tt_reusable_items() {
  local secs="$1" goals="$2" rest g picks ids tab
  tt_reuse_on || return 0
  tt_reuse_list
  TR_OBJ_REPO="$TT_WORK"
  tab=$(printf '\t')
  if [ -n "$secs" ]; then
    picks=$(tr_lane_pick "$TT_REUSE_GDIR" "$secs" "$TT_TREE" "$TT_REUSE_COMMIT" "$TT_REUSE_BASE" \
      "$(tt_doubles)" "$TT_REUSE_LIST" tt_lane_digest)
    while IFS="$tab" read -r ids _; do
      [ -n "$ids" ] || continue
      rest="$ids,"
      while [ -n "$rest" ]; do
        g="${rest%%,*}"
        rest="${rest#*,}"
        [ -z "$g" ] || printf '절 %s\n' "$g"
      done
    done <<EOF
$picks
EOF
  fi
  rest="${goals:+$goals,}"
  while [ -n "$rest" ]; do
    g="${rest%%,*}"
    rest="${rest#*,}"
    [ -n "$g" ] || continue
    if tr_reuse_find "$TT_REUSE_GDIR" "make:$g" "$TT_TREE" "$TT_REUSE_COMMIT" "$TT_REUSE_BASE" \
      "$(tt_doubles)" "$TT_REUSE_LIST" > /dev/null; then
      printf '목표 %s\n' "$g"
    fi
  done
  return 0
}

# Prepares item <id> $1 with key $2 to run in a checkout of its own. Sets
# TT_IT_DIR to the checkout (empty: the shared clone) and TT_IT_REC to 1 when
# the run may be recorded.
tt_item_prepare() {
  local d="$TT_DIR/items/$1" key="$2"
  TT_IT_DIR=""
  TT_IT_REC=0
  tt_reuse_on || return 0
  tr_excluded "$key" && return 0
  tt_reuse_list
  [ -s "$TT_REUSE_LIST" ] || return 0
  if mkdir -p "$TT_DIR/items" && tt_item_checkout "$d" && tr_baseline "$d" "$d" "$TT_REUSE_LIST" && tr_shims "$d" "$d"; then
    TT_IT_DIR="$d"
    if tr_canary "$d"; then
      TT_IT_REC=1
    else
      printf '%s: 읽기가 atime 을 움직이지 않는 볼륨 — %s 는 기록하지 않는다\n' "$TT_PREFIX" "$key" >&2
    fi
  else
    printf '%s: 항목 체크아웃을 준비하지 못했다 — %s 는 공유 복제본에서 돈다\n' "$TT_PREFIX" "$key" >&2
    rm -rf "$d" "$d".*
  fi
  return 0
}

# After the item in checkout $1 (empty: none) with key $3 ended with status
# $2: records the pass when $4 is 1, then removes the checkout.
tt_item_done() {
  local d="$1" rc="$2" key="$3" rec="$4"
  [ -n "$d" ] || return 0
  if [ "$rc" = 0 ] && [ "$rec" = 1 ]; then
    if ! tr_collect "$d" "$d" "$TT_REUSE_LIST" "$d.read" \
      || ! tr_record_write "$TT_REUSE_GDIR" "$key" "$TT_TREE" "$TT_REUSE_COMMIT" "$TT_REUSE_BASE" "$(tt_doubles)" "$TT_REUSE_LIST" "$d.read"; then
      printf '%s: 통과 기록을 쓰지 못했다 — %s\n' "$TT_PREFIX" "$key" >&2
    fi
  fi
  rm -rf "$d" "$d".*
  return 0
}

# A LANE THAT MAY BE RECORDED RUNS IN A CLONE OF ITS OWN, and runs a copy of
# that clone's test-gate.sh kept beside it, outside it: the file is tens of
# thousands of lines and a lane runs a cut of it, so the clone's copy must not
# be read whole and land in every lane's read set. What the cut holds is proven
# by its digest instead, taken from the copy before the baseline. Each step that
# fails leaves the lane to run as the steps before it allowed, unrecorded: no
# clone, in the shared clone with the tree's own file; no copy, in its clone
# with the clone's own file; no digest or no canary, in its clone with the copy.

# Prepares lane <id> $1 over sections $2 with key $3. Sets TT_IT_DIR (the
# clone; empty: the shared one), TT_LN_GATE (the copy; empty: the tree's own
# file or the double), TT_LN_DIG (the cut digest) and TT_IT_REC.
tt_lane_prepare() {
  local d="$TT_DIR/items/$1" ids="$2" key="$3" gate="${CC_TEST_TREE_GATE:-}" dig
  TT_IT_DIR=""
  TT_LN_GATE=""
  TT_LN_DIG=""
  TT_IT_REC=0
  tt_reuse_on || return 0
  tt_reuse_list
  [ -s "$TT_REUSE_LIST" ] || return 0
  if ! { mkdir -p "$TT_DIR/items" && tt_item_checkout "$d"; }; then
    printf '%s: 레인 복제본을 준비하지 못했다 — %s 는 공유 복제본에서 돈다\n' "$TT_PREFIX" "$key" >&2
    rm -rf "$d" "$d".*
    return 0
  fi
  TT_IT_DIR="$d"
  if [ -z "$gate" ]; then
    if mkdir -p "$d.gate" && cp "$d/scripts/test-gate.sh" "$d.gate/test-gate.sh"; then
      TT_LN_GATE="$d.gate/test-gate.sh"
    else
      printf '%s: 레인의 test-gate.sh 를 복제본 밖에 두지 못했다 — %s 는 기록하지 않는다\n' "$TT_PREFIX" "$key" >&2
      return 0
    fi
  fi
  dig=$(
    cd "$d" || exit 2
    tt_unset_callers
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
    CC_TEST_GATE_REPO_ROOT="$d"
    export CC_TEST_GATE_REPO_ROOT
    if [ -n "$gate" ]; then exec "$gate" --sections "$ids" --cut-digest < /dev/null 2>/dev/null; fi
    exec bash "$TT_LN_GATE" --sections "$ids" --cut-digest < /dev/null 2>/dev/null
  ) || dig=""
  case "$dig" in
    *[!0-9a-f]*|'')
      printf '%s: 컷 다이제스트를 얻지 못했다 — %s 는 기록하지 않는다\n' "$TT_PREFIX" "$key" >&2
      return 0 ;;
  esac
  TT_LN_DIG="$dig"
  if ! { tr_baseline "$d" "$d" "$TT_REUSE_LIST" && tr_shims "$d" "$d"; }; then
    printf '%s: 레인의 읽기 기준선을 깔지 못했다 — %s 는 기록하지 않는다\n' "$TT_PREFIX" "$key" >&2
    return 0
  fi
  if tr_canary "$d"; then
    TT_IT_REC=1
  else
    printf '%s: 읽기가 atime 을 움직이지 않는 볼륨 — %s 는 기록하지 않는다\n' "$TT_PREFIX" "$key" >&2
  fi
  return 0
}

# Records the pass of lane <i> $1: the read set of its clone, under the cut
# digest taken before it ran.
tt_lane_record() {
  local i="$1" d="${TT_PJ_IT[$1]:-}"
  [ -n "$d" ] || return 1
  tr_collect "$d" "$d" "$TT_REUSE_LIST" "$d.read" \
    && tr_lane_write "$TT_REUSE_GDIR" "${TT_PJ_ARG[$i]}" "$TT_TREE" "$TT_REUSE_COMMIT" "$TT_REUSE_BASE" \
      "$(tt_doubles)" "$TT_REUSE_LIST" "$d.read" "${TT_PJ_DIG[$i]:-}"
}

# The cut digest of sections $1 on the tested tree, from the shared clone's own
# test-gate.sh (or the double): what a lane record's `컷증명` is compared with.
tt_lane_digest() {
  tt_gate --sections "$1" --cut-digest 2>/dev/null
}

# 0 when the lane that ended with status $1 and wrote output file $2 passed:
# exit 0, the suite's total line, and no failed assertion in it.
tt_lane_ok() {
  local tot
  [ "$1" = 0 ] || return 1
  tot=$(grep -E '^test-gate: [0-9]+ passed, [0-9]+ failed$' "$2" 2>/dev/null | tail -n 1)
  [ -n "$tot" ] || return 1
  [ "${tot##*, }" = "0 failed" ]
}

# After lane <i> $1 ended with status $2: records its pass when it may be
# recorded and it passed, then removes its clone and the copy beside it.
tt_lane_done() {
  local i="$1" rc="$2" d="${TT_PJ_IT[$1]:-}"
  [ -n "$d" ] || return 0
  if [ "${TT_PJ_REC[$i]:-0}" = 1 ] && tt_lane_ok "$rc" "$TT_POOL_DIR/job-$i/out"; then
    tt_lane_record "$i" || printf '%s: 통과 기록을 쓰지 못했다 — %s\n' "$TT_PREFIX" "${TT_PJ_KEY[$i]}" >&2
  fi
  rm -rf "$d" "$d".*
  return 0
}

# --- the job pool --------------------------------------------------------------
#
# SECTIONS RUN AS LANES, EACH GOAL AS A JOB, AT MOST TT_JOBS AT A TIME. The
# lanes are cut by the tested tree's own gate-shard.sh over that tree's
# test-gate.sh, so two named sections CI would put in one shard share a lane
# and a `needs:` closure never runs in two lanes. When no cut can be had (a
# test-gate double without a gate-shard double, a tree whose gate-shard.sh
# lacks --only, a cut that fails)
# every section runs in one lane: the same coverage, only slower. A job that
# holds an item TT_LAST_FAILED names starts first; then the heaviest job starts
# first and a job with no estimate counts as the heaviest, so a long
# job does not start last. bash 3.2: no `wait -n` and no associative arrays; a
# slot is watched with kill -0. A job is judged when it is reaped, and a
# failure is said at once — the `실패 확정` line and the job's whole output —
# so the output after the pool does not repeat it. Without a stop condition
# every job runs to its end, so one run names every failure; with TT_DEADLINE
# past or TT_FAIL_FAST 1 after a failure the pool starts nothing more, stops
# the running jobs, records none of them and names them, with the jobs it
# never started, on a `끝나지 않은 항목` line. With TT_FAIL_DRAIN 1 as well, a
# failure only stops the starting: the running jobs end, are judged and
# recorded as usual, and the pool ends when none is left running, naming the
# jobs it never started as unfinished; a deadline met meanwhile stops them.

# The estimate of key $1 in the estimate file $2 in whole seconds, or nothing.
tt_pool_est_of() {
  awk -F '\t' -v k="$1" '$1 == k && $2 ~ /^[0-9]+(\.[0-9]+)?$/ { v = int($2 + 0.5) } END { if (v != "") print v }' "$2" 2>/dev/null
}

# `<n>초`, or 없음 for an unknown estimate.
tt_pool_secs() {
  if [ -n "$1" ]; then printf '%s초' "$1"; else printf '없음'; fi
}

# The lanes of <ids> into file $2 (`<k><TAB><load><TAB><ids>` per lane), in $3
# lanes (default TT_JOBS). 1 when the tested tree cannot cut them. The double
# CC_TEST_TREE_SHARD takes the same arguments as the tree's gate-shard.sh.
tt_pool_cut() {
  local secs="$1" out="$2" shards="${3:-$TT_JOBS}" rc shard=(bash scripts/gate-shard.sh) tim=()
  if [ -n "${CC_TEST_TREE_SHARD:-}" ]; then shard=("$CC_TEST_TREE_SHARD"); fi
  if [ -f "$TT_POOL_DIR/timing.tsv" ]; then tim=(--timing "$TT_POOL_DIR/timing.tsv"); fi
  (cd "$TT_WORK" && tt_scrubbed "${shard[@]}" --suite scripts/test-gate.sh --shards "$shards" \
    --only "$secs" ${tim[@]+"${tim[@]}"} --table < /dev/null > "$out" 2>/dev/null)
  rc=$?
  [ "$rc" = 0 ] && [ -s "$out" ]
}

# Starts job $1 in the background: stdin closed, both streams into its own
# file. A lane gets its own TMPDIR, XDG_STATE_HOME and marker file, and merges
# its times into TT_RECORD; a goal runs as tt_make does and records nothing.
# Call it right after ts_slot_take let the job start: with slots off or nested
# the job execs as it always did; otherwise it runs under the job shell of
# scripts/test-slots.sh, which measures its weight when it holds slots, and
# CC_TEST_SLOT_HELD=1 is passed on to it whether it holds slots or started
# without one at the wait cap.
tt_pool_start() {
  local i="$1" jd gate="${CC_TEST_TREE_GATE:-}" mk="${CC_TEST_TREE_MAKE:-make}" how="$TS_MODE" key
  key=$(ts_job_key "${TT_PJ_KEY[$i]}")
  jd="$TT_POOL_DIR/job-$i"
  mkdir -p "$jd/tmp" "$jd/state" || return 1
  if [ "${TT_PJ_KIND[$i]}" = lane ]; then
    (
      # A lane in a clone of its own runs there behind its watching shims, with
      # the copy beside the clone (or the double) told where the clone is; a
      # lane in the shared clone runs the tree's own file, which finds its
      # checkout from its own path, so an inherited handoff is dropped.
      local it="${TT_PJ_IT[$i]:-}" suite=(bash scripts/test-gate.sh)
      cd "${it:-$TT_WORK}" || exit 2
      tt_unset_callers
      if [ -n "$it" ]; then
        PATH="$it.shim:$PATH"
        export PATH
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
        CC_TEST_GATE_REPO_ROOT="$it"
        export CC_TEST_GATE_REPO_ROOT
        if [ -n "${TT_PJ_GCOPY[$i]:-}" ]; then suite=(bash "${TT_PJ_GCOPY[$i]}"); fi
      else
        unset CC_TEST_GATE_REPO_ROOT
      fi
      if [ -n "$gate" ]; then suite=("$gate"); fi
      TMPDIR="$jd/tmp" XDG_STATE_HOME="$jd/state" CC_GATE_TIMING_OUT="$jd/marks.tsv" CC_GATE_TIMING_RECORD="${TT_RECORD:-off}"
      export TMPDIR XDG_STATE_HOME CC_GATE_TIMING_OUT CC_GATE_TIMING_RECORD
      if [ "$how" = exec ]; then exec "${suite[@]}" --sections "${TT_PJ_ARG[$i]}"; fi
      CC_TEST_SLOT_HELD=1
      export CC_TEST_SLOT_HELD
      ts_job_shell bg "$key" "${suite[@]}" --sections "${TT_PJ_ARG[$i]}"
      exit $?
    ) < /dev/null > "$jd/out" 2>&1 &
  else
    (
      cd "${TT_PJ_IT[$i]:-$TT_WORK}" || exit 2
      if [ -n "${TT_PJ_IT[$i]:-}" ]; then
        PATH="${TT_PJ_IT[$i]}.shim:$PATH"
        export PATH
        unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR
      fi
      export MAKEFLAGS='' MFLAGS='' MAKELEVEL=''
      tt_unset_callers
      CC_GATE_TIMING_RECORD=off
      export CC_GATE_TIMING_RECORD
      if [ "$how" = exec ]; then exec "$mk" --no-print-directory "${TT_PJ_ARG[$i]}"; fi
      CC_TEST_SLOT_HELD=1
      export CC_TEST_SLOT_HELD
      ts_job_shell bg "$key" "$mk" --no-print-directory "${TT_PJ_ARG[$i]}"
      exit $?
    ) < /dev/null > "$jd/out" 2>&1 &
  fi
  TT_PJ_PID[$i]=$!
  TT_PJ_T0[$i]=$(date +%s)
  TT_POOL_PIDS="$TT_POOL_PIDS $!"
  return 0
}

# Marks job $1 finished with exit status $2 and says so, with the word $3
# (default 끝; 끊음 for a stopped job).
tt_pool_finish() {
  local i="$1" rc="$2" word="${3:-끝}" p left=""
  TT_PJ_DONE[$i]=1
  TT_PJ_RC[$i]="$rc"
  ts_release "${TT_PJ_SLOTS[$i]:-}"
  TT_PJ_SLOTS[$i]=""
  TT_PJ_EL[$i]=$(( $(date +%s) - ${TT_PJ_T0[$i]:-$(date +%s)} ))
  for p in $TT_POOL_PIDS; do
    [ "$p" = "${TT_PJ_PID[$i]:-}" ] || left="$left $p"
  done
  TT_POOL_PIDS="$left"
  printf '%s: %s — %s rc=%s %d초\n' "$TT_PREFIX" "$word" "${TT_PJ_NAME[$i]}" "$rc" "${TT_PJ_EL[$i]}" >&2
}

# The lines of TT_LAST_FAILED that count: `<epoch><TAB><절|목표><TAB><id or goal>`,
# not from the future and no older than TT_LAST_FAILED_MAX_AGE. A broken line, an
# old one and a file that cannot be read count as absent.
tt_last_failed_lines() {
  [ -n "${TT_LAST_FAILED:-}" ] && [ -f "$TT_LAST_FAILED" ] || return 0
  awk -F '\t' -v now="$(date +%s)" -v max="$TT_LAST_FAILED_MAX_AGE" \
    'NF == 3 && $1 ~ /^[0-9]+$/ && ($2 == "절" || $2 == "목표") && $3 != "" && now - $1 >= 0 && now - $1 <= max' \
    "$TT_LAST_FAILED" 2>/dev/null
  return 0
}

# The recorded names of kind $1 (절 or 목표), as `,a,b,`.
tt_last_failed_names() {
  tt_last_failed_lines | awk -F '\t' -v k="$1" '$2 == k { s = s $3 "," } END { printf ",%s", s }'
}

# Takes the comma-joined names $2 of kind $1 out of the record and puts the
# comma-joined names $3 in with the time now, one line per name. The file is
# replaced whole by a rename; a failure to write changes nothing and is not
# said, because the record decides only the order.
tt_last_failed_update() {
  local kind="$1" drop="$2" add="$3" old new tmp
  [ -n "${TT_LAST_FAILED:-}" ] && [ ! -d "$TT_LAST_FAILED" ] || return 0
  old=$(tt_last_failed_lines)
  new=$(printf '%s\n' "$old" | awk -F '\t' -v k="$kind" -v names=",$drop,$add," -v add="$add" -v now="$(date +%s)" '
    $0 != "" && !($2 == k && index(names, "," $3 ",")) { print }
    END {
      n = split(add, a, ",")
      for (i = 1; i <= n; i++) if (a[i] != "" && !(a[i] in seen)) { seen[a[i]] = 1; printf "%s\t%s\t%s\n", now, k, a[i] }
    }')
  [ "$new" != "$old" ] || return 0
  tmp=$(mktemp "${TT_LAST_FAILED%/*}/.cc-cmds-last-failed.XXXXXX" 2>/dev/null) || return 0
  { [ -z "$new" ] || printf '%s\n' "$new"; } > "$tmp" 2>/dev/null && mv -f "$tmp" "$TT_LAST_FAILED" 2>/dev/null || rm -f "$tmp" 2>/dev/null
  return 0
}

# Puts the judgement of the ended job $1 into the record: the items it failed
# go in, a job that passed takes its own items out.
tt_last_failed_note() {
  local i="$1" kind=목표
  [ "${TT_PJ_KIND[$i]}" != lane ] || kind=절
  if [ "${TT_PJ_BAD[$i]:-0}" = 1 ]; then
    tt_last_failed_update "$kind" "" "${TT_PJ_FIDS[$i]}"
  else
    tt_last_failed_update "$kind" "${TT_PJ_ARG[$i]}" ""
  fi
}

# The sort key of job $1 against the recorded sections $2 and goals $3 (as
# tt_last_failed_names prints them): 0 when it holds a recorded item, else 1.
tt_pool_first() {
  local i="$1" rest id
  if [ "${TT_PJ_KIND[$i]}" = goal ]; then
    case "$3" in *",${TT_PJ_ARG[$i]},"*) printf 0; return 0 ;; esac
  else
    rest="${TT_PJ_ARG[$i]},"
    while [ -n "$rest" ]; do
      id="${rest%%,*}"
      rest="${rest#*,}"
      [ -n "$id" ] || continue
      case "$2" in *",$id,"*) printf 0; return 0 ;; esac
    done
  fi
  printf 1
}

# Whether job $1 was asked for by name. Without TT_NAMED no job is.
tt_pool_named() {
  [ -n "${TT_NAMED+x}" ] || return 1
  [ "${TT_PJ_KIND[$1]}" = goal ] || return 0
  case ",$TT_NAMED," in *",${TT_PJ_ARG[$1]},"*) return 0 ;; esac
  return 1
}

# The first sort key of job $1: 1 for a derived goal of a TT_NAMED pool, else 0.
tt_pool_rank() {
  if [ -z "${TT_NAMED+x}" ] || tt_pool_named "$1"; then printf 0; else printf 1; fi
}

# Judges the ended job $1: TT_PJ_BAD[$1] 1 when it failed, and TT_PJ_FIDS[$1]
# the items it failed. A goal fails on a nonzero exit; a lane on a nonzero
# exit, a missing total line or a total line that counts a failure — the
# judgement the lane's record was written under. With $2 `say` it also prints
# why.
tt_pool_judge() {
  local i="$1" say="${2:-}" rc="${TT_PJ_RC[$1]}" bad=0 rr
  TT_PJ_BAD[$i]=0
  TT_PJ_FIDS[$i]=""
  if [ "${TT_PJ_KIND[$i]}" = lane ]; then
    if [ "$rc" != 0 ]; then
      [ -z "$say" ] || printf '%s: %s 가 종료 코드 %s 로 끝났다\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}" "$rc" >&2
      bad=1
    fi
    if ! grep -Eq '^test-gate: [0-9]+ passed, [0-9]+ failed$' "$TT_POOL_DIR/job-$i/out" 2>/dev/null; then
      [ -z "$say" ] || printf '%s: %s 의 출력에 합계 줄(test-gate: <n> passed, <n> failed)이 없다\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}" >&2
      bad=1
    elif ! tt_lane_ok 0 "$TT_POOL_DIR/job-$i/out"; then
      [ -z "$say" ] || printf '%s: %s 의 합계 줄이 실패를 센다\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}" >&2
      bad=1
    fi
    if [ "$bad" = 1 ]; then
      rr=$(sed -n 's/^test-gate: 실패한 절만 다시 — bash scripts\/test-gate.sh --sections \([^ ]*\)$/\1/p' "$TT_POOL_DIR/job-$i/out" 2>/dev/null | tail -n 1)
      TT_PJ_FIDS[$i]="${rr:-${TT_PJ_ARG[$i]}}"
    fi
  elif [ "$rc" != 0 ]; then
    [ -z "$say" ] || printf '%s: %s 가 종료 코드 %s 로 끝났다\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}" "$rc" >&2
    bad=1
    TT_PJ_FIDS[$i]="${TT_PJ_ARG[$i]}"
  fi
  TT_PJ_BAD[$i]="$bad"
}

tt_pool_run() {
  local secs="$1" goals="$2" est lanes n=0 i k load ids rest g e h jeff tab
  local t0 now lastp next=0 ndone=0 running=0 rc old oi fsecs="" fgoals="" picks took shards
  local stop="" nfail=0 pids usecs="" ugoals="" lfsecs lfgoals drain="" noslot=0
  local order=()
  tab=$(printf '\t')
  TT_PJ_KIND=(); TT_PJ_ARG=(); TT_PJ_NAME=(); TT_PJ_EST=(); TT_PJ_PID=(); TT_PJ_T0=()
  TT_PJ_DONE=(); TT_PJ_RC=(); TT_PJ_EL=(); TT_PJ_KEY=(); TT_PJ_SLOTS=()
  TT_PJ_PREP=(); TT_PJ_IT=(); TT_PJ_REC=(); TT_PJ_REUSED=(); TT_PJ_GCOPY=(); TT_PJ_DIG=()
  TT_PJ_BAD=(); TT_PJ_FIDS=(); TT_PJ_SHOWN=(); TT_PJ_CUT=()
  TT_FAILED_SECTIONS=""
  TT_FAILED_GOALS=""
  TT_UNFINISHED_SECTIONS=""
  TT_UNFINISHED_GOALS=""
  TT_CUT_GOALS=""
  TT_DONE_ITEMS=""
  [ -n "$secs" ] || [ -n "$goals" ] || return 0
  TT_POOL_DIR="$TT_DIR/pool"
  if ! mkdir -p "$TT_POOL_DIR"; then
    printf '%s: 잡 풀 디렉터리를 만들지 못했다\n' "$TT_PREFIX" >&2
    TT_FAILED="${secs:+절=$secs}"
    [ -z "$goals" ] || TT_FAILED="${TT_FAILED:+$TT_FAILED }목표=$goals"
    return 1
  fi

  # Lane records first: the sections a taken record covers do not run, and
  # only the rest is estimated, cut and run, so a failed lane names only
  # sections that ran. With nothing left to run the pool is done.
  if [ -n "$secs" ] && tt_reuse_on; then
    tt_reuse_list
    TR_OBJ_REPO="$TT_WORK"
    picks=$(tr_lane_pick "$TT_REUSE_GDIR" "$secs" "$TT_TREE" "$TT_REUSE_COMMIT" "$TT_REUSE_BASE" \
      "$(tt_doubles)" "$TT_REUSE_LIST" tt_lane_digest)
    took=","
    while IFS="$tab" read -r ids h e how; do
      [ -n "$ids" ] || continue
      printf '%s: 재사용 절 %s ← %s (%s%s)\n' "$TT_PREFIX" "$ids" "$h" "$e" "$(tt_reuse_how "$how")" >&2
      TT_REUSED_SECTIONS="${TT_REUSED_SECTIONS:+$TT_REUSED_SECTIONS,}$ids"
      TT_DONE_ITEMS="${TT_DONE_ITEMS:+$TT_DONE_ITEMS,}$ids"
      tt_last_failed_update 절 "$ids" ""
      took="$took$ids,"
    done <<EOF
$picks
EOF
    if [ "$took" != "," ]; then
      rest="$secs,"
      secs=""
      while [ -n "$rest" ]; do
        g="${rest%%,*}"
        rest="${rest#*,}"
        [ -n "$g" ] || continue
        case "$took" in *",$g,"*) continue ;; esac
        secs="${secs:+$secs,}$g"
      done
      printf '%s: 다시 쓴 절 %d개 — 남은 절 %s\n' "$TT_PREFIX" \
        "$(printf '%s' "$TT_REUSED_SECTIONS" | tr ',' '\n' | grep -c .)" "$(tt_or_none "$secs")" >&2
    fi
    [ -n "$secs" ] || [ -n "$goals" ] || return 0
  fi

  # The estimates: what the record and the census know, read by the tested
  # tree's own test-gate, which also writes the table the cut weighs with. A
  # tree that does not know --estimate leaves them empty.
  est="$TT_POOL_DIR/estimate.txt"
  (
    CC_GATE_TIMING_RECORD="${TT_RECORD:-off}"
    export CC_GATE_TIMING_RECORD
    if [ -n "$secs" ]; then
      tt_gate --estimate --sections "$secs" ${goals:+--goals "$goals"} --timing-table "$TT_POOL_DIR/timing.tsv"
    else
      tt_gate --estimate --goals "$goals"
    fi
  ) > "$est" 2>/dev/null

  if [ -n "$secs" ]; then
    lanes="$TT_POOL_DIR/lanes.tsv"
    # With reuse on, lanes are cut to about ten minutes each and at least one
    # per job, so a run killed midway leaves the lanes that finished recorded;
    # the jobs still bound how many run at once.
    shards="$TT_JOBS"
    if tt_reuse_on; then
      e=$(sed -n 's/^test-gate: 예상 합계 — \([0-9][0-9]*\)초.*$/\1/p' "$est" | tail -n 1)
      if [ -n "$e" ] && [ $(( (e + 599) / 600 )) -gt "$shards" ]; then shards=$(( (e + 599) / 600 )); fi
    fi
    if { [ -n "${CC_TEST_TREE_GATE:-}" ] && [ -z "${CC_TEST_TREE_SHARD:-}" ]; } || ! tt_pool_cut "$secs" "$lanes" "$shards"; then
      printf '%s: 레인 분할 불가 — 한 레인으로 돈다\n' "$TT_PREFIX" >&2
      printf '1\t-\t%s\n' "$secs" > "$lanes"
    fi
    h=$(tt_pool_est_of @head "$est")
    while IFS="$tab" read -r k load ids; do
      [ -n "$ids" ] || continue
      e=""
      case "$load" in
        -) e=$(sed -n 's/^test-gate: 예상 합계 — \([0-9][0-9]*\)초.*$/\1/p' "$est" | tail -n 1) ;;
        ''|*[!0-9]*) ;;
        *) if [ -f "$TT_POOL_DIR/timing.tsv" ]; then e=$(( (load + 500) / 1000 + ${h:-0} )); fi ;;
      esac
      TT_PJ_KIND[$n]=lane; TT_PJ_ARG[$n]="$ids"; TT_PJ_NAME[$n]="레인 $k($ids)"; TT_PJ_EST[$n]="$e"
      TT_PJ_KEY[$n]="lane:$ids"
      n=$((n + 1))
    done < "$lanes"
  fi
  if [ -n "$goals" ]; then
    rest="$goals,"
    while [ -n "$rest" ]; do
      g="${rest%%,*}"
      rest="${rest#*,}"
      [ -n "$g" ] || continue
      TT_PJ_KIND[$n]=goal; TT_PJ_ARG[$n]="$g"; TT_PJ_NAME[$n]="목표 $g"; TT_PJ_KEY[$n]="make:$g"
      TT_PJ_EST[$n]=$(tt_pool_est_of "make:$g" "$est")
      n=$((n + 1))
    done
  fi
  [ "$n" -gt 0 ] || return 0
  jeff="$TT_JOBS"
  [ "$jeff" -le "$n" ] || jeff="$n"
  TT_JOBS_USED="$jeff"

  # In a TT_NAMED pool the asked-for jobs first; then what failed last time, so
  # an item that still fails says so early; then the longest estimate, then the
  # order the jobs were put in.
  lfsecs=$(tt_last_failed_names 절)
  lfgoals=$(tt_last_failed_names 목표)
  order=($(i=0; while [ "$i" -lt "$n" ]; do printf '%s\t%s\t%s\t%s\n' "$(tt_pool_rank "$i")" "$(tt_pool_first "$i" "$lfsecs" "$lfgoals")" "${TT_PJ_EST[$i]:-999999999}" "$i"; i=$((i + 1)); done \
    | sort -t "$tab" -k1,1n -k2,2n -k3,3nr -k4,4n | cut -f4))

  # Each job starts only once it has its slots: one try per pass, and a job
  # that cannot have them yet leaves the start loop to the next second. A goal
  # is judged for reuse and given its checkout once, before its first try; a
  # reused goal takes no slot and counts as finished.
  tt_slots_init
  t0=$(date +%s)
  lastp="$t0"
  tt_load_sample 진행
  while [ "$ndone" -lt "$n" ]; do
    if [ -n "${TT_DEADLINE:-}" ] && [ "$(date +%s)" -ge "$TT_DEADLINE" ]; then
      stop="시간 예산 마감"
    elif [ "${TT_FAIL_FAST:-0}" = 1 ] && [ "$nfail" -gt 0 ]; then
      stop="실패 확정"
    fi
    if [ "$stop" = "실패 확정" ] && [ "${TT_FAIL_DRAIN:-0}" = 1 ]; then
      # Draining: the line is said once, on entry, with the jobs running then;
      # nothing more starts but the asked-for jobs of a TT_NAMED pool, and the
      # running jobs are reaped below as usual until none is left. A deadline
      # met meanwhile takes the branch below.
      if [ -z "$drain" ]; then
        drain=1
        if [ -n "${TT_NAMED+x}" ]; then
          printf '%s: 멈춤 — %s · 유도 목표의 새 잡을 시작하지 않고 도는 잡 %d개는 끝까지 돌려 기록한다\n' "$TT_PREFIX" "$stop" "$running" >&2
        else
          printf '%s: 멈춤 — %s · 새 잡을 시작하지 않고 도는 잡 %d개는 끝까지 돌려 기록한다\n' "$TT_PREFIX" "$stop" "$running" >&2
        fi
      fi
      if [ "$running" -eq 0 ]; then
        { [ "$next" -lt "$n" ] && tt_pool_named "${order[$next]}"; } || break
      fi
    elif [ -n "$stop" ]; then
      # The running jobs are stopped, waited for and left unrecorded; their
      # checkouts go as a failed job's do.
      pids=""
      k=0
      while [ "$k" -lt "$next" ]; do
        i="${order[$k]}"
        k=$((k + 1))
        [ -z "${TT_PJ_DONE[$i]:-}" ] || continue
        pids="$pids ${TT_PJ_PID[$i]}"
      done
      printf '%s: 멈춤 — %s · 새 잡을 시작하지 않고 도는 잡 %d개를 끊는다\n' "$TT_PREFIX" "$stop" "$running" >&2
      # shellcheck disable=SC2086
      tt_pool_stop "$(tt_stop_grace)" $pids
      k=0
      while [ "$k" -lt "$next" ]; do
        i="${order[$k]}"
        k=$((k + 1))
        [ -z "${TT_PJ_DONE[$i]:-}" ] || continue
        wait "${TT_PJ_PID[$i]}" 2>/dev/null
        rc=$?
        TT_PJ_CUT[$i]=1
        tt_pool_finish "$i" "$rc" 끊음
        if [ "${TT_PJ_KIND[$i]}" = lane ]; then
          tt_lane_done "$i" 1
        else
          tt_item_done "${TT_PJ_IT[$i]:-}" 1 "${TT_PJ_KEY[$i]}" 0
          if [ "$stop" = "시간 예산 마감" ]; then TT_CUT_GOALS="${TT_CUT_GOALS:+$TT_CUT_GOALS,}${TT_PJ_ARG[$i]}"; fi
        fi
        running=$((running - 1))
      done
      break
    fi
    noslot=0
    while [ "$running" -lt "$jeff" ] && [ "$next" -lt "$n" ]; do
      i="${order[$next]}"
      [ -z "$drain" ] || tt_pool_named "$i" || break
      if [ "${TT_PJ_KIND[$i]}" = goal ] && [ -z "${TT_PJ_PREP[$i]:-}" ]; then
        TT_PJ_PREP[$i]=1
        if tt_item_reuse "${TT_PJ_KEY[$i]}"; then
          TT_PJ_REUSED[$i]=1
          TT_PJ_DONE[$i]=1
          TT_PJ_RC[$i]=0
          TT_PJ_EL[$i]=0
          tt_last_failed_update 목표 "${TT_PJ_ARG[$i]}" ""
          next=$((next + 1))
          ndone=$((ndone + 1))
          continue
        fi
        tt_item_prepare "$i" "${TT_PJ_KEY[$i]}"
        TT_PJ_IT[$i]="$TT_IT_DIR"
        TT_PJ_REC[$i]="$TT_IT_REC"
      fi
      if [ "${TT_PJ_KIND[$i]}" = lane ] && [ -z "${TT_PJ_PREP[$i]:-}" ]; then
        TT_PJ_PREP[$i]=1
        tt_lane_prepare "$i" "${TT_PJ_ARG[$i]}" "${TT_PJ_KEY[$i]}"
        TT_PJ_IT[$i]="$TT_IT_DIR"
        TT_PJ_GCOPY[$i]="$TT_LN_GATE"
        TT_PJ_DIG[$i]="$TT_LN_DIG"
        TT_PJ_REC[$i]="$TT_IT_REC"
      fi
      ts_slot_take "${TT_PJ_NAME[$i]}" "${TT_PJ_KEY[$i]}" || { noslot=1; break; }
      TT_PJ_SLOTS[$i]="$TS_GOT"
      next=$((next + 1))
      if tt_pool_start "$i"; then
        running=$((running + 1))
      else
        TT_PJ_T0[$i]=$(date +%s)
        tt_pool_finish "$i" 1
        if [ "${TT_PJ_KIND[$i]}" = lane ]; then
          tt_lane_done "$i" 1
        else
          tt_item_done "${TT_PJ_IT[$i]:-}" 1 "${TT_PJ_KEY[$i]}" 0
        fi
        tt_pool_judge "$i"
        tt_last_failed_note "$i"
        nfail=$((nfail + 1))
        TT_PJ_SHOWN[$i]=1
        [ -z "${TT_FAIL_HOOK:-}" ] || "$TT_FAIL_HOOK" "${TT_PJ_FIDS[$i]}"
        tt_load_sample 실패 "${TT_PJ_FIDS[$i]}" "${TT_PJ_T0[$i]}"
        printf '%s: 실패 확정 — %s rc=1 (시작하지 못했다)\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}" >&2
        ndone=$((ndone + 1))
      fi
    done
    sleep 1
    k=0
    while [ "$k" -lt "$next" ]; do
      i="${order[$k]}"
      k=$((k + 1))
      [ -z "${TT_PJ_DONE[$i]:-}" ] || continue
      kill -0 "${TT_PJ_PID[$i]}" 2>/dev/null && continue
      wait "${TT_PJ_PID[$i]}"
      rc=$?
      tt_pool_finish "$i" "$rc"
      if [ "${TT_PJ_KIND[$i]}" = lane ]; then
        tt_lane_done "$i" "$rc"
      else
        tt_item_done "${TT_PJ_IT[$i]:-}" "$rc" "${TT_PJ_KEY[$i]}" "${TT_PJ_REC[$i]:-0}"
      fi
      tt_pool_judge "$i"
      tt_last_failed_note "$i"
      if [ "${TT_PJ_BAD[$i]}" = 1 ]; then
        nfail=$((nfail + 1))
        TT_PJ_SHOWN[$i]=1
        [ -z "${TT_FAIL_HOOK:-}" ] || "$TT_FAIL_HOOK" "${TT_PJ_FIDS[$i]}"
        tt_load_sample 실패 "${TT_PJ_FIDS[$i]}" "${TT_PJ_T0[$i]}"
        printf '%s: 실패 확정 — %s rc=%s\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}" "$rc" >&2
        printf '=== %s: 잡 %s ===\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}" >&2
        cat "$TT_POOL_DIR/job-$i/out" >&2 2>/dev/null
      fi
      running=$((running - 1))
      ndone=$((ndone + 1))
    done
    now=$(date +%s)
    if [ "$ndone" -lt "$n" ] && [ $((now - lastp)) -ge "${TT_PROGRESS_SECS:-60}" ]; then
      old=""; oi=""
      k=0
      while [ "$k" -lt "$next" ]; do
        i="${order[$k]}"
        k=$((k + 1))
        [ -z "${TT_PJ_DONE[$i]:-}" ] || continue
        if [ -z "$old" ] || [ "${TT_PJ_T0[$i]}" -lt "$old" ]; then old="${TT_PJ_T0[$i]}"; oi="$i"; fi
      done
      if [ -n "$oi" ]; then
        printf '%s: 진행 — 끝난 잡 %d/%d · 가장 오래 도는 잡 %s %d초째(예상 %s) · 전체 %d초\n' "$TT_PREFIX" \
          "$ndone" "$n" "${TT_PJ_NAME[$oi]}" $((now - old)) "$(tt_pool_secs "${TT_PJ_EST[$oi]}")" $((now - t0)) >&2
      fi
      if [ "$noslot" = 1 ] && [ "$running" -eq 0 ]; then tt_load_sample 진행 1; else tt_load_sample 진행; fi
      lastp="$now"
    fi
  done

  # The output of every job not said at its failure, in the order they were
  # put in the pool, then the verdicts of the jobs that ended. A stopped job
  # and one never started are not judged: they are unfinished.
  : > "$TT_POOL_DIR/goal-times.tsv"
  i=0
  while [ "$i" -lt "$n" ]; do
    if [ -z "${TT_PJ_SHOWN[$i]:-}" ]; then
      printf '=== %s: 잡 %s ===\n' "$TT_PREFIX" "${TT_PJ_NAME[$i]}"
      if [ -n "${TT_PJ_REUSED[$i]:-}" ]; then printf '재사용 — 돌리지 않았다\n'; fi
      if [ -z "${TT_PJ_DONE[$i]:-}" ]; then printf '시작하지 않았다\n'; fi
      if [ -n "${TT_PJ_CUT[$i]:-}" ]; then printf '끊었다 — 판정하지 않는다\n'; fi
      cat "$TT_POOL_DIR/job-$i/out" 2>/dev/null
    fi
    i=$((i + 1))
  done
  i=0
  while [ "$i" -lt "$n" ]; do
    if [ -z "${TT_PJ_DONE[$i]:-}" ] || [ -n "${TT_PJ_CUT[$i]:-}" ]; then
      # A job never started may still hold the checkout it was given.
      if [ -z "${TT_PJ_DONE[$i]:-}" ]; then
        if [ "${TT_PJ_KIND[$i]}" = lane ]; then tt_lane_done "$i" 1; else tt_item_done "${TT_PJ_IT[$i]:-}" 1 "${TT_PJ_KEY[$i]}" 0; fi
      fi
      if [ "${TT_PJ_KIND[$i]}" = lane ]; then
        usecs="${usecs:+$usecs,}${TT_PJ_ARG[$i]}"
      else
        ugoals="${ugoals:+$ugoals,}${TT_PJ_ARG[$i]}"
      fi
      i=$((i + 1))
      continue
    fi
    TT_DONE_ITEMS="${TT_DONE_ITEMS:+$TT_DONE_ITEMS,}${TT_PJ_ARG[$i]}"
    [ -n "${TT_PJ_REUSED[$i]:-}" ] || tt_pool_judge "$i" say
    if [ "${TT_PJ_BAD[$i]:-0}" = 1 ]; then
      if [ "${TT_PJ_KIND[$i]}" = lane ]; then
        fsecs="${fsecs:+$fsecs,}${TT_PJ_FIDS[$i]}"
      else
        fgoals="${fgoals:+$fgoals,}${TT_PJ_FIDS[$i]}"
      fi
    elif [ "${TT_PJ_KIND[$i]}" = goal ] && [ -z "${TT_PJ_REUSED[$i]:-}" ]; then
      printf 'make:%s\t%s\n' "${TT_PJ_ARG[$i]}" "${TT_PJ_EL[$i]}" >> "$TT_POOL_DIR/goal-times.tsv"
    fi
    i=$((i + 1))
  done
  TT_UNFINISHED_SECTIONS="$usecs"
  TT_UNFINISHED_GOALS="$ugoals"

  # A goal's time goes into the record once, after the pool, through the tested
  # tree's test-gate; a tree that does not know --record-add drops it.
  if [ -n "$TT_RECORD" ] && [ -s "$TT_POOL_DIR/goal-times.tsv" ]; then
    (
      CC_GATE_TIMING_RECORD="$TT_RECORD"
      export CC_GATE_TIMING_RECORD
      tt_gate --record-add "$TT_POOL_DIR/goal-times.tsv"
    ) > /dev/null 2>&1
  fi

  TT_FAILED_SECTIONS="$fsecs"
  TT_FAILED_GOALS="$fgoals"
  TT_FAILED="${fsecs:+절=$fsecs}"
  [ -z "$fgoals" ] || TT_FAILED="${TT_FAILED:+$TT_FAILED }목표=$fgoals"
  if [ -n "$usecs" ] || [ -n "$ugoals" ]; then
    printf '%s: 끝나지 않은 항목 — %s\n' "$TT_PREFIX" "$usecs${usecs:+${ugoals:+,}}$ugoals" >&2
  fi
  [ -z "$TT_FAILED" ] || return 1
  if [ -n "$usecs" ] || [ -n "$ugoals" ]; then return 5; fi
  return 0
}

tt_section_markers() {
  tt_git show "$1:scripts/test-gate.sh" 2>/dev/null | sed -n 's/^# --- section: \([^ |]*\) |.*$/\1/p'
}

# Sections the base added since the merge base: a hint, never a list to run.
tt_base_added_ids() {
  local base="$1" head="$2" mb have want
  TT_ADDED="없음"
  case "${TT_OUTCOME:-}" in 조상|충돌) return 0 ;; esac
  mb=$(tt_git merge-base "$base" "$head" 2>/dev/null) || return 0
  have=$(tt_section_markers "$mb")
  want=$(tt_section_markers "$base")
  TT_ADDED=$(tt_or_none "$(tt_join "$(tt_missing_from "$(tt_join "$want")" "$have")")")
  return 0
}

# Reads a job log (`<job>\t<step>\t<time> <message>` per line) held in the
# variable named $1. Only the message is matched: the job name of a gate shard
# itself contains `gate-shard`, and old logs say `UNKNOWN STEP` in every step.
tt_ci_parse() {
  local __log="${!1}" f1 f2 f3 msg t ids="" in_block=0 block_done=0 got_list=0 rest
  TT_CI_MERGE=""
  TT_CI_HEAD=""
  TT_CI_BASE=""
  TT_CI_SECTIONS=""
  TT_CI_GOALS=""
  local re_rest='^rest shard [0-9]+/[0-9]+: (.*)$'
  while IFS=$'\t' read -r f1 f2 f3; do
    [ -n "$f3" ] || continue
    msg="${f3#* }"
    [ "$msg" != "$f3" ] || continue
    msg="${msg%$'\r'}"
    if [ "$in_block" = 1 ]; then
      case "$msg" in
        "test-gate:   id="*)
          t="${msg#test-gate:   id=}"
          ids="${ids:+$ids,}${t%% *}"
          continue
          ;;
        "test-gate: needs 로 함께 도는 절 — "*)
          continue
          ;;
        *)
          in_block=0
          block_done=1
          ;;
      esac
    fi
    case "$msg" in
      *" +"*":refs/remotes/pull/"*"/merge")
        if [ -z "$TT_CI_MERGE" ]; then
          t="${msg##* +}"
          TT_CI_MERGE="${t%%:*}"
        fi
        continue
        ;;
      "HEAD is now at "*" Merge "*" into "*)
        if [ -z "$TT_CI_HEAD" ]; then
          rest="${msg#HEAD is now at }"
          rest="${rest#* }"
          t="${rest#Merge }"
          TT_CI_HEAD="${t%% *}"
          t="${rest##* into }"
          TT_CI_BASE="${t%% *}"
        fi
        continue
        ;;
    esac
    [ -n "$TT_CI_HEAD" ] || continue
    if [ "$block_done" = 0 ] && [ "$in_block" = 0 ]; then
      case "$msg" in
        "test-gate: 좁힌 실행 — 절 "*)
          in_block=1
          got_list=1
          continue
          ;;
      esac
    fi
    if [ "$got_list" != 2 ] && [[ $msg =~ $re_rest ]]; then
      t="${BASH_REMATCH[1]}"
      if [ "$t" != "배정된 목표가 없습니다" ]; then
        TT_CI_GOALS=$(printf '%s' "$t" | tr -s ' ' ',')
        TT_CI_GOALS="${TT_CI_GOALS#,}"
        TT_CI_GOALS="${TT_CI_GOALS%,}"
      fi
      got_list=2
    fi
  done <<EOF
$__log
EOF
  TT_CI_SECTIONS="$ids"
  if [ -z "$TT_CI_MERGE" ] || [ -z "$TT_CI_HEAD" ] || [ -z "$TT_CI_BASE" ]; then
    return 1
  fi
  if [ "$got_list" = 0 ]; then
    return 3
  fi
  return 0
}

# The read that tells whether the base itself was green. check-push and repro
# print it unfiltered; neither calls gh.
tt_base_status_line() {
  printf '%s: base 상태 — gh run list --repo Nharu/cc-cmds --commit %s --json workflowName,conclusion,databaseId — 워크플로마다, 런 없음 또는 진행 중이면 그 워크플로의 베이스 상태는 모름이다 (초록이 아니다)\n' "$1" "$2"
}

# Splits an item step (`절=<ids>`, `목표=<goals>`, or both joined by a space,
# which the job pool gives when sections and goals failed together) into
# TT_STEP_SECTIONS and TT_STEP_GOALS.
tt_failed_parts() {
  local part
  TT_STEP_SECTIONS=""
  TT_STEP_GOALS=""
  for part in $1; do
    case "$part" in
      절=*) TT_STEP_SECTIONS="${part#절=}" ;;
      목표=*) TT_STEP_GOALS="${part#목표=}" ;;
    esac
  done
}

# 0 when <item> is one of the comma list <list>.
tt_in_list() {
  case ",$2," in *",$1,"*) return 0 ;; esac
  return 1
}

# One item cell: `s1,s2` for sections alone, `g1` for goals alone,
# `절=<ids> 목표=<goals>` when both are there, 없음 when neither is.
tt_items_cell() {
  if [ -n "$1" ] && [ -n "$2" ]; then
    printf '절=%s 목표=%s' "$1" "$2"
  else
    tt_or_none "$1$2"
  fi
}

# THE FAILED ITEMS ON THE BASE, ONCE, IN THE JOB POOL. <sections> and <goals>
# are what already failed on the tested tree, which is not run again. This
# checks <base> out in the clone, keeps the items the base can name and runs
# them with tt_pool_run at the caller's TT_JOBS, so every item gets its own
# result even with one slot. An item the base fails too is 기존 결함; one the
# base passes or does not have is 브랜치 결함, unless the base passes it and
# TT_HOLD_ITEMS names it: that one is held back, on a line of its own. A failed
# section the base's rerun line names outside <sections> (a `needs:` closure) is
# not counted. Prints the item lines and sets TT_PRE_ITEMS, TT_BRANCH_ITEMS,
# TT_BASE_DROPPED (item cells, empty for none) and TT_BASE_VERDICT; the caller
# prints the verdict line and then tt_base_contrast_tail. 6 with TT_BASE_WHY
# when the base side gives no verdict.
tt_base_contrast() {
  local base="$1" secs="$2" goals="$3" rc rest it fs="" fg=""
  local psecs="" pgoals="" bsecs="" bgoals="" dsecs="" dgoals="" hsecs="" hgoals="" held=""
  # The base is run to tell a defect apart, so nothing is reused or recorded,
  # and every item runs to its end whatever stop conditions the caller had. The
  # base's failures are not the caller's, so they stay out of its record too.
  local TT_REUSE=0 TT_DEADLINE="" TT_FAIL_FAST=0 TT_LAST_FAILED=""
  TT_PRE_ITEMS=""
  TT_BRANCH_ITEMS=""
  TT_BASE_DROPPED=""
  TT_BASE_VERDICT=""
  TT_BASE_WHY=""
  if ! tt_checkout "$base"; then
    TT_BASE_WHY="base 를 꺼낼 수 없다"
    return 6
  fi
  tt_tree_filter "$secs" "$goals"
  rc=$?
  if [ "$rc" = 1 ]; then
    TT_BASE_WHY="base 트리에서 항목을 나열할 수 없다"
    return 6
  fi
  if [ "$rc" = 0 ]; then
    printf '%s: base 실행 — 절=%s 목표=%s\n' "$TT_PREFIX" "$(tt_or_none "$TT_KEEP_SECTIONS")" "$(tt_or_none "$TT_KEEP_GOALS")"
    tt_pool_run "$TT_KEEP_SECTIONS" "$TT_KEEP_GOALS"
    fs="$TT_FAILED_SECTIONS"
    fg="$TT_FAILED_GOALS"
  fi
  rest="${secs:+$secs,}"
  while [ -n "$rest" ]; do
    it="${rest%%,*}"
    rest="${rest#*,}"
    if ! tt_in_list "$it" "$TT_KEEP_SECTIONS"; then
      dsecs="${dsecs:+$dsecs,}$it"
      bsecs="${bsecs:+$bsecs,}$it"
    elif tt_in_list "$it" "$fs"; then
      psecs="${psecs:+$psecs,}$it"
    elif tt_in_list "$it" "$TT_HOLD_ITEMS"; then
      hsecs="${hsecs:+$hsecs,}$it"
    else
      bsecs="${bsecs:+$bsecs,}$it"
    fi
  done
  rest="${goals:+$goals,}"
  while [ -n "$rest" ]; do
    it="${rest%%,*}"
    rest="${rest#*,}"
    if ! tt_in_list "$it" "$TT_KEEP_GOALS"; then
      dgoals="${dgoals:+$dgoals,}$it"
      bgoals="${bgoals:+$bgoals,}$it"
    elif tt_in_list "$it" "$fg"; then
      pgoals="${pgoals:+$pgoals,}$it"
    elif tt_in_list "$it" "$TT_HOLD_ITEMS"; then
      hgoals="${hgoals:+$hgoals,}$it"
    else
      bgoals="${bgoals:+$bgoals,}$it"
    fi
  done
  [ -z "$psecs$pgoals" ] || TT_PRE_ITEMS=$(tt_items_cell "$psecs" "$pgoals")
  [ -z "$bsecs$bgoals" ] || TT_BRANCH_ITEMS=$(tt_items_cell "$bsecs" "$bgoals")
  [ -z "$dsecs$dgoals" ] || TT_BASE_DROPPED=$(tt_items_cell "$dsecs" "$dgoals")
  if [ -n "$TT_PRE_ITEMS" ] && [ -n "$TT_BRANCH_ITEMS" ]; then
    TT_BASE_VERDICT="브랜치 결함·기존 결함"
  elif [ -n "$TT_PRE_ITEMS" ]; then
    TT_BASE_VERDICT="기존 결함"
  elif [ -n "$TT_BRANCH_ITEMS" ] || [ -z "$hsecs$hgoals" ]; then
    TT_BASE_VERDICT="브랜치 결함"
  fi
  if [ -n "$hsecs$hgoals" ]; then
    held=$(tt_items_cell "$hsecs" "$hgoals")
    TT_BASE_VERDICT="${TT_BASE_VERDICT:+${TT_BASE_VERDICT}·}보류"
  fi
  printf '%s: base 에 없는 항목=%s\n' "$TT_PREFIX" "$(tt_or_none "$TT_BASE_DROPPED")"
  printf '%s: 기존 결함 항목=%s\n' "$TT_PREFIX" "$(tt_or_none "$TT_PRE_ITEMS")"
  printf '%s: 브랜치 결함 항목=%s\n' "$TT_PREFIX" "$(tt_or_none "$TT_BRANCH_ITEMS")"
  [ -z "$held" ] || printf '%s: 판정 보류 항목=%s (실패한 실행은 포화 중이었다)\n' "$TT_PREFIX" "$held"
  return 0
}

# What follows the verdict line of a base contrast that found 기존 결함 items:
# the base status read and what to do with such an item.
tt_base_contrast_tail() {
  [ -n "${TT_PRE_ITEMS:-}" ] || return 0
  tt_base_status_line "$1" "$2"
  printf '%s: 기존 결함 항목은 base 에서도 같이 실패한다 — 이 브랜치가 만든 실패가 아니다. base 의 CI 가 그 항목에서 초록이면 이 기계에서만 나는 실패이므로 다시 돌리지 말고 결함으로 보고한다\n' "$1"
}

# --- CLI: ci-base ------------------------------------------------------------

tt_cli_usage() {
  printf '%s: 사용법 — ci-base --run <id> --repo <owner/name> [--job <id>] / repro --base <40> --head <40> --expect <40> [--sections <ids>] [--goals <goals>] / base-verdict --base <40> --head <40> --expect <40> [--sections <ids>] [--goals <goals>] [--jobs <n>] [--unrelated [--steps <steps>] [--head-logs <dir>] [--deadline <epoch>]] / --self-test\n' "$TT_PREFIX" >&2
}

tt_cli_ci_base() {
  local run="" repo="" job="" gh jobs jid jname jconc failed="" nfail=0 name="" log rc tree v bad=""
  TT_PREFIX="ci-base"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --run) run="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --repo) repo="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --job) job="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      *) tt_cli_usage; return 2 ;;
    esac
  done
  case "$run" in ''|*[!0-9]*) tt_cli_usage; return 2 ;; esac
  case "$job" in *[!0-9]*) tt_cli_usage; return 2 ;; esac
  if ! [[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
    tt_cli_usage
    return 2
  fi
  gh="${CC_TEST_TREE_GH:-gh}"

  jobs=$("$gh" run view "$run" --repo "$repo" --json jobs --jq '.jobs[] | [(.databaseId|tostring), .name, (.conclusion // "")] | @tsv' < /dev/null) || {
    printf 'ci-base: 런 %s 의 잡 목록을 읽지 못했다 (gh run view 실패)\n' "$run" >&2
    return 2
  }
  while IFS=$'\t' read -r jid jname jconc; do
    [ -n "$jid" ] || continue
    if [ -n "$job" ] && [ "$jid" = "$job" ]; then name="$jname"; fi
    if [ "$jconc" = "failure" ]; then
      nfail=$((nfail + 1))
      failed="${failed}  job=${jid} 「${jname}」
"
      if [ -z "$job" ]; then name="$jname"; fi
    fi
  done <<EOF
$jobs
EOF
  if [ -z "$job" ]; then
    if [ "$nfail" != 1 ]; then
      printf 'ci-base: --job 없이는 실패한 잡이 하나여야 한다 — 실패한 잡 %s개\n' "$nfail" >&2
      [ -n "$failed" ] && printf '%s' "$failed" >&2
      return 2
    fi
    job=$(printf '%s' "$failed" | sed -n '1s/^  job=\([0-9]*\) .*$/\1/p')
  elif [ -z "$name" ]; then
    printf 'ci-base: 런 %s 에 잡 %s 가 없다\n' "$run" "$job" >&2
    return 2
  fi

  if [ "$name" = "lint-and-test-macos" ]; then
    printf 'ci-base: 목록 없음 — job=%s 「%s」 는 다윈 목표와 다윈 절을 함께 돌려 로그에 그 잡의 목록 전체가 없다\n' "$job" "$name"
    return 3
  fi

  log=$("$gh" run view "$run" --repo "$repo" --job "$job" --log < /dev/null) || {
    printf 'ci-base: 잡 %s 의 로그를 읽지 못했다 (gh run view --log 실패)\n' "$job" >&2
    return 2
  }
  tt_ci_parse log
  rc=$?
  if [ "$rc" = 1 ]; then
    printf 'ci-base: 체크아웃 줄 없음 — job=%s 의 로그에 merge ref fetch 줄이나 HEAD is now at 줄이 없다\n' "$job" >&2
    return 1
  fi
  tree=$("$gh" api "repos/$repo/git/commits/$TT_CI_MERGE" --jq .tree.sha < /dev/null) || {
    printf 'ci-base: merge 커밋 %s 의 트리를 읽지 못했다 (gh api 실패)\n' "$(printf %q "$TT_CI_MERGE")" >&2
    return 2
  }

  # The values came from a script that ran on the PR's tree; check them before
  # they become a line to paste into a shell.
  for v in "base=$TT_CI_BASE" "head=$TT_CI_HEAD" "merge=$TT_CI_MERGE" "tree=$tree"; do
    tt_is_sha "${v#*=}" || bad="${bad} ${v%%=*}=$(printf %q "${v#*=}")"
  done
  TT_PREFIX="ci-base"
  tt_items_syntax "$TT_CI_SECTIONS" "절" || bad="${bad} sections=$(printf %q "$TT_CI_SECTIONS")"
  tt_items_syntax "$TT_CI_GOALS" "목표" || bad="${bad} goals=$(printf %q "$TT_CI_GOALS")"
  if [ -n "$bad" ]; then
    printf 'ci-base: 로그에서 읽은 값이 형식에 맞지 않아 repro 줄을 찍지 않는다 —%s\n' "$bad" >&2
    return 2
  fi

  printf 'ci-base: run=%s job=%s base=%s head=%s merge=%s tree=%s\n' "$run" "$job" "$TT_CI_BASE" "$TT_CI_HEAD" "$TT_CI_MERGE" "$tree"
  if [ "$rc" = 3 ]; then
    printf 'ci-base: 목록 없음 — job=%s 「%s」 의 로그에 절 목록도 목표 목록도 없다\n' "$job" "$name"
    return 3
  fi
  printf 'ci-base: sections=%s goals=%s\n' "$(tt_or_none "$TT_CI_SECTIONS")" "$(tt_or_none "$TT_CI_GOALS")"
  if [ -z "$TT_CI_SECTIONS" ] && [ -z "$TT_CI_GOALS" ]; then
    printf 'ci-base: 목록 없음 — job=%s 「%s」 의 로그에 절 목록도 목표 목록도 없다\n' "$job" "$name"
    return 3
  fi
  printf 'bash scripts/test-tree.sh repro --base %s --head %s --expect %s%s%s\n' \
    "$TT_CI_BASE" "$TT_CI_HEAD" "$tree" \
    "${TT_CI_SECTIONS:+ --sections $TT_CI_SECTIONS}" "${TT_CI_GOALS:+ --goals $TT_CI_GOALS}"
  return 0
}

# --- CLI: repro --------------------------------------------------------------

# The `도장:` line: what check-push recorded for this head's tree, against CI.
tt_repro_stamp_line() {
  local base="$1" head="$2" secs="$3" gd htree stamp sbase="" ssecs="" v="" cmp only line
  gd=$(git rev-parse --git-common-dir 2>/dev/null) && gd=$(cd "$gd" 2>/dev/null && pwd) || gd=""
  htree=$(tt_git rev-parse --verify --quiet "$head^{tree}" 2>/dev/null) || htree=""
  stamp="$gd/cc-cmds-check-push/$htree"
  if [ -z "$gd" ] || [ -z "$htree" ] || [ ! -f "$stamp" ]; then
    printf '%s: 도장: base=도장없음 CI base=%s 도장없음 · CI 에만 있는 절=도장없음\n' "$TT_PREFIX" "$base"
    return 0
  fi
  while IFS= read -r line; do
    case "$line" in
      v=*) v="${line#v=}" ;;
      base=*) sbase="${line#base=}" ;;
      sections=*) ssecs="${line#sections=}" ;;
    esac
  done < "$stamp"
  if [ "$v" != 2 ]; then
    printf '%s: 도장: base=v1 CI base=%s v1 · CI 에만 있는 절=기록없음\n' "$TT_PREFIX" "$base"
    return 0
  fi
  if [ "$sbase" = "$base" ]; then cmp="같음"; else cmp="다름"; fi
  [ "$ssecs" != "없음" ] || ssecs=""
  only=$(tt_join "$(tt_missing_from "$secs" "$(printf '%s' "$ssecs" | tr ',' '\n')")")
  printf '%s: 도장: base=%s CI base=%s %s · CI 에만 있는 절=%s\n' "$TT_PREFIX" "$(tt_or_none "$sbase")" "$base" "$cmp" "$(tt_or_none "$only")"
}

tt_cli_repro() {
  local base="" head="" expect="" secs="" goals="" rc mrc hrc=0 lrc=0 lane_tmp="" lane_state="" verdict
  # A reproduction runs every item to its end: no deadline, no early stop.
  TT_DEADLINE=""
  TT_FAIL_FAST=0
  TT_PREFIX="test-tree repro"
  TT_SECVAR="--sections"
  TT_GOALVAR="--goals"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --base) base="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --head) head="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --expect) expect="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --sections) secs="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --goals) goals="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      *) tt_cli_usage; return 2 ;;
    esac
  done
  if ! tt_is_sha "$base" || ! tt_is_sha "$head" || ! tt_is_sha "$expect"; then
    printf 'test-tree repro: --base·--head·--expect 는 모두 40자 hex 여야 한다\n' >&2
    return 2
  fi
  if [ -z "$secs" ] && [ -z "$goals" ]; then
    printf 'test-tree repro: --sections 나 --goals 가 적어도 하나 있어야 한다\n' >&2
    return 2
  fi
  TT_HINT=""
  if ! tt_items_syntax "$secs" "절" || ! tt_items_syntax "$goals" "목표"; then
    printf '%s\n' "$TT_HINT" >&2
    return 2
  fi

  trap 'tt_cleanup' EXIT
  tt_clone || return 2
  tt_build "$base" "$head"
  rc=$?
  if [ "$rc" = 4 ]; then
    printf 'test-tree repro: 객체 없음 — %s 가 이 저장소에 없다. git fetch --no-tags --refmap= origin %s (게이트 --surface 읽기 --reach 협업) 로 받은 뒤 다시 돌린다\n' "$TT_MISSING_OBJ" "$TT_MISSING_OBJ" >&2
    printf 'test-tree repro: 닫힌 PR 의 head 는 refs/pull/<n>/head 로 광고되지만 merge ref 는 광고되지 않는다 — 그래서 repro 는 merge ref 를 받지 않고 base 와 head 로 트리를 만든다\n' >&2
    return 4
  fi
  [ "$rc" = 0 ] || { printf 'test-tree repro: 트리를 만들지 못했다\n' >&2; return 2; }
  if [ "$TT_OUTCOME" = "충돌" ]; then
    printf 'test-tree repro: 합침=충돌 %s — 합친 트리가 없어 아무것도 돌리지 않았다\n' "$(tt_or_none "$TT_CONFLICTS")"
    return 3
  fi
  if [ "$TT_TREE" != "$expect" ]; then
    printf 'test-tree repro: 트리 불일치 — 만든 트리 %s 가 --expect %s 와 다르다, 아무것도 돌리지 않았다\n' "$TT_TREE" "$expect" >&2
    return 5
  fi
  printf 'test-tree repro: 시험 트리 — 합침=%s base=%s base출처=지정 head=%s tree=%s 절=%s 목표=%s 절+베이스=없음 fetch=없음 대역=%s\n' \
    "$TT_OUTCOME" "$base" "$head" "$TT_TREE" "$(tt_or_none "$secs")" "$(tt_or_none "$goals")" "$(tt_doubles)"

  tt_check_items "$secs" "$goals"
  rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s\n' "$TT_HINT" >&2
    return "$rc"
  fi
  tt_run_items "$TT_SECTIONS" "$TT_GOALS"
  mrc=$?

  # THE SAME SECTIONS ONCE MORE IN A LANE, when the merged tree passed them. A
  # check-push lane runs with its own TMPDIR and XDG_STATE_HOME under the job
  # pool, and a section that fails only there passes the direct run above and
  # would read as 재현 불가. The lane is the pool's own (tt_pool_start), with
  # TT_JOBS still 1, so its environment is the one check-push gives its lanes.
  # Goals do not run in a lane and are not run again.
  if [ "$mrc" = 0 ] && [ -n "$TT_SECTIONS" ]; then
    printf 'test-tree repro: 레인 재실행 — 절=%s 를 잡 풀의 레인 하나로 한 번 더 돈다\n' "$TT_SECTIONS"
    tt_pool_run "$TT_SECTIONS" ""
    lrc=$?
    lane_tmp="$TT_POOL_DIR/job-0/tmp"
    lane_state="$TT_POOL_DIR/job-0/state"
  fi

  # A failure the tested tree (and, merged, the head alone) gave is contrasted
  # with the base before it is named: the items the base fails too are
  # 기존 결함, the rest 브랜치 결함.
  if [ "$lrc" != 0 ]; then
    verdict="환경 차이"
  elif [ "$TT_OUTCOME" = "조상" ]; then
    if [ "$mrc" != 0 ]; then
      tt_failed_parts "$TT_FAILED"
      if ! tt_base_contrast "$base" "$TT_STEP_SECTIONS" "$TT_STEP_GOALS"; then
        printf 'test-tree repro: 판정 없음 — %s\n' "$TT_BASE_WHY"
        return 6
      fi
      verdict="$TT_BASE_VERDICT"
    else
      verdict="재현 불가"
    fi
  else
    if ! tt_checkout "$head"; then
      printf 'test-tree repro: 판정 없음 — head 를 꺼낼 수 없다\n'
      return 6
    fi
    tt_tree_filter "$secs" "$goals"
    rc=$?
    if [ "$rc" = 1 ]; then
      printf 'test-tree repro: 판정 없음 — head 트리에서 항목을 나열할 수 없다\n'
      return 6
    fi
    if [ "$rc" = 6 ]; then
      printf 'test-tree repro: 판정 없음 — head 에 남는 항목이 없다 (헤드에 없는 항목=%s)\n' "$(tt_or_none "$TT_DROPPED")"
      return 6
    fi
    printf 'test-tree repro: 헤드에 없는 항목=%s\n' "$(tt_or_none "$TT_DROPPED")"
    tt_run_items "$TT_KEEP_SECTIONS" "$TT_KEEP_GOALS"
    hrc=$?
    if [ "$mrc" = 0 ]; then
      verdict="재현 불가"
    elif [ "$hrc" = 0 ]; then
      verdict="트리 차이"
    else
      tt_failed_parts "$TT_FAILED"
      if ! tt_base_contrast "$base" "$TT_STEP_SECTIONS" "$TT_STEP_GOALS"; then
        printf 'test-tree repro: 판정 없음 — %s\n' "$TT_BASE_WHY"
        return 6
      fi
      verdict="$TT_BASE_VERDICT"
    fi
  fi

  printf 'test-tree repro: 판정=%s%s\n' "$verdict" "${lane_tmp:+ 레인 TMPDIR=$lane_tmp}"
  case "$verdict" in
    "트리 차이") tt_base_status_line "test-tree repro" "$base" ;;
    "브랜치 결함"|"기존 결함"|"브랜치 결함·기존 결함") tt_base_contrast_tail "test-tree repro" "$base" ;;
    "재현 불가") printf 'test-tree repro: CI 에서 실패한 것은 잡의 목록 전체다 — 돌린 항목이 그 전부가 아니면 ci-base 가 찍은 목록 전체로 다시 돌린다\n' ;;
    "환경 차이")
      printf 'test-tree repro: 레인 TMPDIR=%s XDG_STATE_HOME=%s 실패한 절=%s\n' "$lane_tmp" "$lane_state" "$(tt_or_none "$TT_FAILED_SECTIONS")"
      printf 'test-tree repro: 합친 트리를 직접 돌리면 통과하고 레인에서만 실패한다 — 스위트의 환경 격리 결함이다. check-push 를 다시 돌리지 말고 결함으로 보고한다\n' ;;
  esac
  tt_repro_stamp_line "$base" "$head" "$secs"
  return 0
}

# --- CLI: base-verdict -------------------------------------------------------

# Clones, builds the tree of <base> and <head> and holds it to <expect>.
tt_verdict_tree() {
  local base="$1" head="$2" expect="$3" rc
  tt_clone || return 2
  tt_build "$base" "$head"
  rc=$?
  if [ "$rc" = 4 ]; then
    printf 'test-tree base-verdict: 객체 없음 — %s 가 이 저장소에 없다. git fetch --no-tags --refmap= origin %s (게이트 --surface 읽기 --reach 협업) 로 받은 뒤 다시 돌린다\n' "$TT_MISSING_OBJ" "$TT_MISSING_OBJ" >&2
    return 4
  fi
  [ "$rc" = 0 ] || { printf 'test-tree base-verdict: 트리를 만들지 못했다\n' >&2; return 2; }
  if [ "$TT_OUTCOME" = "충돌" ]; then
    printf 'test-tree base-verdict: 합침=충돌 %s — 합친 트리가 없어 아무것도 돌리지 않았다\n' "$(tt_or_none "$TT_CONFLICTS")"
    return 3
  fi
  if [ "$TT_TREE" != "$expect" ]; then
    printf 'test-tree base-verdict: 트리 불일치 — 만든 트리 %s 가 --expect %s 와 다르다, 아무것도 돌리지 않았다\n' "$TT_TREE" "$expect" >&2
    return 5
  fi
  return 0
}

# Standard input with what differs from run to run taken out: a clone's
# checkout and the clone's own directory become one token each, every run of
# digits `N`, and a `FAIL: <name> — <detail>` line keeps no detail.
tt_fail_norm() {
  LC_ALL=C sed -E \
    -e 's#[^[:space:]"=:(]*/cc-test-tree\.[A-Za-z0-9]{6}/(tree|items/[^/[:space:]":)]+)#@checkout@#g' \
    -e 's#[^[:space:]"=:(]*/cc-test-tree\.[A-Za-z0-9]{6}#@clone@#g' \
    -e 's/[0-9]+/N/g' \
    | LC_ALL=C awk '{
        i = index($0, "FAIL: ")
        if (i > 0) { j = index(substr($0, i), " — "); if (j > 0) $0 = substr($0, 1, i + j - 2) }
        print
      }'
}

# The lines of file $1 that hold FAIL as a word of its own.
tt_fail_lines() {
  LC_ALL=C grep -aE '(^|[^A-Za-z0-9_])FAIL([^A-Za-z0-9_]|$)' "$1"
}

# Standard input with the random part of every mktemp name under a clone of this
# library called the same: each run draws its own, and a lane of the gate suite
# closes its output with the path of one. The part is six characters in a name
# with a template and ten in the `tmp.` name mktemp picks without one.
tt_rand_norm() {
  LC_ALL=C sed -E \
    -e ':a' \
    -e 's#(/cc-test-tree\.[A-Za-z0-9]{6}/[^[:space:]]*\.)([A-Za-z0-9]{6}|[A-Za-z0-9]{10})([^A-Za-z0-9]|$)#\1@rand@\3#' \
    -e 'ta'
}

# The lines of normalised standard input that a run said itself: blank lines,
# make's own messages and what the wrappers of a `run/...` recipe add are not
# its. scripts/suite-guard.sh closes every run with a line of its own.
tt_own_lines() {
  LC_ALL=C grep -a '[^[:space:]]' \
    | LC_ALL=C grep -avE '^([^[:space:]]*make(\[N\])?: |(::error::)?suite-guard(\[[^]]*\])?: |bash scripts/(test-slots|suite-guard)\.sh )'
}

# What make said last, in file $1, of a recipe that died (`Error 1`,
# `Killed: 9`), with its number kept.
tt_make_end() {
  LC_ALL=C sed -nE 's/^[^[:space:]]*make(\[[0-9]+\])?: \*\*\* .*\] +//p' "$1" | tail -n 1
}

# Whether the outputs $1 and $2 close alike, with $3.x and $3.y left holding what
# each run said itself: the last line of either stands in both as many times.
# The one exception is a failure line closing the tested tree's output $1, which
# tt_same_failure compares itself; it looks only for failure lines the base
# lacks, so a failure line closing the base's output is counted here, and a run
# that stopped before the base's last failure does not close alike. Two runs
# that said nothing close alike; one that did and one that did not do not.
tt_same_last() {
  local f last
  tt_rand_norm < "$1" | tt_fail_norm | tt_own_lines > "$3.x"
  tt_rand_norm < "$2" | tt_fail_norm | tt_own_lines > "$3.y"
  [ -s "$3.x" ] || [ -s "$3.y" ] || return 0
  for f in "$3.x" "$3.y"; do
    last=$(tail -n 1 "$f")
    [ -n "$last" ] || return 1
    printf '%s\n' "$last" > "$3.z"
    if [ "$f" = "$3.x" ] && tt_fail_lines "$3.z" > /dev/null; then continue; fi
    [ "$(LC_ALL=C grep -acFx -e "$last" "$3.x")" = "$(LC_ALL=C grep -acFx -e "$last" "$3.y")" ] || return 1
  done
  return 0
}

# Whether the runs behind outputs $1 (tested tree) and $2 (base) got to the same
# end, with $3 naming the scratch files. A run that died midway holds only
# lines the base has too, so its lines alone would read as the base's failure.
# Each run must say something itself, make must name the same error, and the
# outputs must close alike.
tt_same_end() {
  [ "$(tt_make_end "$1")" = "$(tt_make_end "$2")" ] || return 1
  tt_same_last "$1" "$2" "$3" && [ -s "$3.x" ]
}

# Whether one unit failed the same way on both trees: both runs got to the same
# end, and every failure line of the tested tree's output $1 is a failure line
# of the base's output $2, as many times. When either side has no failure line,
# whole outputs are compared. $3 names the scratch files.
tt_same_failure() {
  tt_same_end "$1" "$2" "$3" || return 1
  if tt_fail_lines "$1" > /dev/null && tt_fail_lines "$2" > /dev/null; then
    tt_fail_lines "$1" | tt_fail_norm | LC_ALL=C sort > "$3.a"
    tt_fail_lines "$2" | tt_fail_norm | LC_ALL=C sort > "$3.b"
  else
    tt_fail_norm < "$1" | LC_ALL=C sort > "$3.a" || return 1
    tt_fail_norm < "$2" | LC_ALL=C sort > "$3.b" || return 1
  fi
  [ "$(LC_ALL=C comm -23 "$3.a" "$3.b" | grep -c '')" = 0 ]
}

tt_past_deadline() {
  [ -n "${TT_DEADLINE:-}" ] && [ "$(date +%s)" -ge "$TT_DEADLINE" ]
}

# Runs every recipe command of the make target $1 in the checked-out tree, past
# the failed ones, and records each in $2/cmds/<n>/: cmd, out, err, rc. make
# hands a command to its SHELL, so a SHELL of our own sees them one by one; it
# gives the command's output and status back untouched, because the values of
# `$(shell …)` pass through it too. The exit status of make itself goes to
# $2/rc. 1, with nothing left in $2, when the deadline stopped it.
tt_step_record() {
  local step="$1" out="$2" mk="${CC_CHECK_PUSH_MAKE:-make}" got pid t0
  rm -rf "$out"
  mkdir -p "$out/cmds" || return 1
  {
    printf '#!/bin/bash\n'
    printf 'unset MAKEFLAGS MFLAGS MAKEOVERRIDES\n'
    if [ -n "${SHELL+x}" ]; then printf 'SHELL=%q\nexport SHELL\n' "$SHELL"; else printf 'unset SHELL\n'; fi
    cat <<'EOF'
n=1
until mkdir "${0%/*}/cmds/$n" 2> /dev/null; do
  [ -d "${0%/*}/cmds/$n" ] || exec /bin/sh "$@"
  n=$((n + 1))
done
d="${0%/*}/cmds/$n"
printf '%s' "${!#}" > "$d/cmd"
/bin/sh "$@" > "$d/out" 2> "$d/err"
rc=$?
printf '%s\n' "$rc" > "$d/rc"
cat "$d/out"
cat "$d/err" >&2
exit "$rc"
EOF
  } > "$out/sh"
  chmod +x "$out/sh"
  tt_slots_init
  ts_slot_wait "단계 $step" "make:$step"
  got="$TS_GOT"
  tt_load_sample 시작
  t0=$(date +%s)
  (
    cd "$TT_WORK" || exit 2
    unset MAKEFLAGS MFLAGS MAKELEVEL MAKEOVERRIDES GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    if [ "$TS_MODE" = held ] || [ "$TS_MODE" = free ]; then
      CC_TEST_SLOT_HELD=1
      export CC_TEST_SLOT_HELD
    fi
    tt_unset_callers
    exec "$mk" "$step" -i "SHELL=$out/sh"
  ) > "$out/make.out" 2>&1 < /dev/null &
  pid=$!
  TT_POOL_PIDS="$pid"
  while tt_pid_alive "$pid"; do
    if tt_past_deadline; then
      tt_pool_stop "$(tt_stop_grace)" "$pid"
      wait "$pid" 2>/dev/null
      TT_POOL_PIDS=""
      ts_release "$got"
      rm -rf "$out"
      printf '%s: 끊음 — 단계 %s (시간 예산 마감)\n' "$TT_PREFIX" "$step"
      return 1
    fi
    sleep 1
  done
  wait "$pid"
  printf '%s\n' "$?" > "$out/rc"
  if [ "$(cat "$out/rc")" != 0 ] || [ -n "$(tt_step_failed "$out")" ]; then tt_load_sample 실패 "$step" "$t0"; fi
  TT_POOL_PIDS=""
  ts_release "$got"
  printf '%s: 끝 — 단계 %s %d초\n' "$TT_PREFIX" "$step" $(($(date +%s) - t0))
  return 0
}

# The numbers of the failed commands tt_step_record left in $1, in order.
tt_step_failed() {
  local n=1
  while [ -d "$1/cmds/$n" ]; do
    [ "$(cat "$1/cmds/$n/rc" 2>/dev/null)" = 0 ] || printf '%s\n' "$n"
    n=$((n + 1))
  done
}

# Sets TT_UR_BASE and TT_UR_RERUN, the two cells of the serial step $3, from
# its records on the tested tree $1 and on the base $2. The run on the tested tree
# is the one repeat the step gets: check-push had already failed it there.
tt_step_cells() {
  local h="$1" b="$2" hf bf n m same one
  TT_UR_BASE="판정 못 함"
  TT_UR_RERUN="안 함"
  [ -f "$h/rc" ] || return 0
  hf=$(tt_step_failed "$h")
  # make itself failed before or beside its commands: it names nothing to compare.
  if [ "$(cat "$h/rc")" != 0 ]; then
    TT_UR_RERUN="실패"
    return 0
  fi
  if [ -n "$hf" ]; then TT_UR_RERUN="실패"; else TT_UR_RERUN="통과"; fi
  [ -f "$b/rc" ] || return 0
  if [ "$(cat "$b/rc")" != 0 ]; then
    # A `$(shell …)` value is recorded as a command too, so a missing target is
    # read from make's own message and not from an empty record.
    if LC_ALL=C grep -q "No rule to make target .$3[^A-Za-z0-9_.-]" "$b/make.out" 2>/dev/null; then TT_UR_BASE="없음"; fi
    return 0
  fi
  # A make that ran no command gives nothing to judge by.
  [ -d "$h/cmds/1" ] && [ -d "$b/cmds/1" ] || return 0
  bf=$(tt_step_failed "$b")
  if [ -z "$bf" ]; then
    TT_UR_BASE="통과"
    return 0
  fi
  TT_UR_BASE="다른 실패"
  [ -n "$hf" ] || return 0
  same=1
  for n in $hf; do
    cat "$h/cmds/$n/out" "$h/cmds/$n/err" > "$h/cmds/$n/all"
    one=0
    for m in $bf; do
      cmp -s "$h/cmds/$n/cmd" "$b/cmds/$m/cmd" || continue
      # Another exit status is another end of the same command.
      cmp -s "$h/cmds/$n/rc" "$b/cmds/$m/rc" || continue
      # Joined, the end of standard output would hide behind standard error.
      tt_same_last "$h/cmds/$n/out" "$b/cmds/$m/out" "$h/cmp" || continue
      tt_same_last "$h/cmds/$n/err" "$b/cmds/$m/err" "$h/cmp" || continue
      cat "$b/cmds/$m/out" "$b/cmds/$m/err" > "$b/cmds/$m/all"
      if tt_same_failure "$h/cmds/$n/all" "$b/cmds/$m/all" "$h/cmp"; then one=1; break; fi
    done
    if [ "$one" = 0 ]; then same=0; break; fi
  done
  if [ "$same" = 1 ]; then
    TT_UR_BASE="같은 실패"
    TT_UR_RERUN="안 함"
  fi
  return 0
}

# The output of every failed lane the pool just ran, joined, to standard output.
tt_pool_failed_lanes() {
  local i=0
  while [ "$i" -lt "${#TT_PJ_KIND[@]}" ]; do
    if [ "${TT_PJ_KIND[$i]}" = lane ] && [ "${TT_PJ_BAD[$i]:-0}" = 1 ]; then cat "$TT_POOL_DIR/job-$i/out" 2>/dev/null; fi
    i=$((i + 1))
  done
}

# The base cell of the item $1 that the base's pool ran or left: $2 the items
# the base has, $3 the ones that failed there, $4 the ones left unfinished, $5
# and $6 the tested tree's and the base's output.
tt_item_base_cell() {
  if ! tt_in_list "$1" "$2"; then
    printf '없음'
  elif tt_in_list "$1" "$4"; then
    printf '판정 못 함'
  elif ! tt_in_list "$1" "$3"; then
    printf '통과'
  elif [ ! -f "$5" ] || [ ! -f "$6" ]; then
    printf '판정 못 함'
  elif tt_same_failure "$5" "$6" "$TT_DIR/unrelated/cmp"; then
    printf '같은 실패'
  else
    printf '다른 실패'
  fi
}

# WHICH FAILURES THE BASE GIVES AS WELL. The failed steps $2, goals $3 and
# sections $4 of the tested tree against the base $1. A unit is what is compared
# at once: a command of a step, a goal, or every failed lane together — the
# sections a lane holds cannot be told apart in its output. Steps are recorded
# on both trees; goals and sections run on the base alone and are compared with
# the output check-push kept in $5, one file an item (`/` as `_`). An item that
# is not 같은 실패 runs once more on the tested tree, which is told but decides
# nothing. The lines go to $TT_DIR/unrelated/lines.tsv; what the deadline keeps
# from being compared is 판정 못 함. 6 when the base names nothing.
tt_unrelated() {
  local base="$1" steps="$2" goals="$3" secs="$4" logs="$5" d="$TT_DIR/unrelated" step g n i rc cell
  local keeps="" keepg="" bfs="" bfg="" bun="" ran=0 rgoals="" rsecs="" rran=0 rf="" run="" seen=""
  # The phase of the load samples: the tested tree runs again here, the base's
  # tree runs for the comparison.
  local TT_LOAD_PHASE="재실행"
  TT_UR_BASE=""
  TT_UR_RERUN=""
  mkdir -p "$d/base-logs" || return 2
  : > "$d/lines.tsv"
  tt_check_items "$secs" "$goals"
  rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s\n' "$TT_HINT"
    return "$rc"
  fi
  secs="$TT_SECTIONS"
  for step in $(printf '%s' "$steps" | tr ',' ' '); do
    tt_past_deadline && break
    tt_checkout "$TT_COMMIT" || return 2
    tt_step_record "$step" "$d/head-$step" || break
  done
  TT_LOAD_PHASE="베이스"
  for step in $(printf '%s' "$steps" | tr ',' ' '); do
    tt_past_deadline && break
    tt_checkout "$base" || return 6
    tt_step_record "$step" "$d/base-$step" || break
  done
  if [ -n "$goals$secs" ] && ! tt_past_deadline; then
    tt_checkout "$base" || return 6
    tt_tree_filter "$secs" "$goals"
    rc=$?
    [ "$rc" != 1 ] || { printf '%s: 판정 없음 — base 트리에서 항목을 나열할 수 없다\n' "$TT_PREFIX"; return 6; }
    keeps="$TT_KEEP_SECTIONS"
    keepg="$TT_KEEP_GOALS"
    ran=1
    if [ "$rc" = 0 ]; then
      tt_pool_run "$keeps" "$keepg"
      bfs="$TT_FAILED_SECTIONS"
      bfg="$TT_FAILED_GOALS"
      bun="$TT_UNFINISHED_SECTIONS,$TT_UNFINISHED_GOALS"
      i=0
      while [ "$i" -lt "${#TT_PJ_KIND[@]}" ]; do
        [ "${TT_PJ_KIND[$i]}" != goal ] || cp "$TT_POOL_DIR/job-$i/out" "$d/base-logs/${TT_PJ_ARG[$i]//\//_}" 2>/dev/null
        i=$((i + 1))
      done
      tt_pool_failed_lanes > "$d/base-lanes"
    fi
  fi
  TT_LOAD_PHASE="재실행"
  # The tested tree's failed lanes: a lane stands under each section it failed.
  if [ -n "$secs" ]; then
    : > "$d/head-lanes"
    for g in $(printf '%s' "$secs" | tr ',' ' '); do
      [ -n "$logs" ] && [ -f "$logs/${g//\//_}" ] || { rm -f "$d/head-lanes"; break; }
      n=$(cksum < "$logs/${g//\//_}")
      case "$seen" in *"|$n|"*) continue ;; esac
      seen="$seen|$n|"
      cat "$logs/${g//\//_}" >> "$d/head-lanes"
    done
  fi
  : > "$d/cells"
  for g in $(printf '%s' "$goals" | tr ',' ' '); do
    cell="판정 못 함"
    [ "$ran" = 0 ] || cell=$(tt_item_base_cell "$g" "$keepg" "$bfg" "$bun" "$logs/${g//\//_}" "$d/base-logs/${g//\//_}")
    printf '%s\t%s\n' "$g" "$cell" >> "$d/cells"
    [ "$cell" = "같은 실패" ] || rgoals="${rgoals:+$rgoals,}$g"
  done
  for g in $(printf '%s' "$secs" | tr ',' ' '); do
    cell="판정 못 함"
    [ "$ran" = 0 ] || cell=$(tt_item_base_cell "$g" "$keeps" "$bfs" "$bun" "$d/head-lanes" "$d/base-lanes")
    printf '%s\t%s\n' "$g" "$cell" >> "$d/cells"
    [ "$cell" = "같은 실패" ] || rsecs="${rsecs:+$rsecs,}$g"
  done
  if [ -n "$rgoals$rsecs" ] && ! tt_past_deadline && tt_checkout "$TT_COMMIT"; then
    tt_pool_run "$rsecs" "$rgoals"
    rran=1
    rf="$TT_FAILED_SECTIONS,$TT_FAILED_GOALS"
    run="$TT_UNFINISHED_SECTIONS,$TT_UNFINISHED_GOALS"
  fi
  for step in $(printf '%s' "$steps" | tr ',' ' '); do
    for n in $(tt_step_failed "$d/head-$step"); do
      printf '명령\t%s\t%s\n' "$step" "$(tr '\n\t' '  ' < "$d/head-$step/cmds/$n/cmd")" >> "$d/lines.tsv"
    done
    tt_step_cells "$d/head-$step" "$d/base-$step" "$step"
    printf '항목\t%s\t%s\t%s\n' "$step" "$TT_UR_BASE" "$TT_UR_RERUN" >> "$d/lines.tsv"
  done
  while IFS=$'\t' read -r g cell; do
    [ -n "$g" ] || continue
    TT_UR_RERUN="안 함"
    if [ "$rran" = 1 ] && tt_in_list "$g" "$rgoals,$rsecs" && ! tt_in_list "$g" "$run"; then
      if tt_in_list "$g" "$rf"; then TT_UR_RERUN="실패"; else TT_UR_RERUN="통과"; fi
    fi
    printf '항목\t%s\t%s\t%s\n' "$g" "$cell" "$TT_UR_RERUN" >> "$d/lines.tsv"
  done < "$d/cells"
  return 0
}

# The items of commit $1 whose last recorded cause is 부하, comma-joined, from
# the cause record check-push keeps in the common git directory. An attempt's
# first line for an item is the one that counts, and the latest attempt's cause
# wins. Nothing without a record.
tt_held_items() {
  local gd f
  gd=$(git rev-parse --git-common-dir 2>/dev/null) && gd=$(cd "$gd" 2>/dev/null && pwd) || return 0
  f="$gd/cc-cmds-check-push-cause/$1"
  [ -f "$f" ] || return 0
  LC_ALL=C awk -F '\t' '
    $1 == "항목" && !(($2, $3) in seen) {
      seen[$2, $3] = 1
      at = $2
      sub(/-.*/, "", at)
      if (!($3 in when)) names[++n] = $3
      if (!($3 in when) || at + 0 >= when[$3]) { when[$3] = at + 0; cause[$3] = $4 }
    }
    END {
      for (i = 1; i <= n; i++) if (cause[names[i]] == "부하") { printf "%s%s", sep, names[i]; sep = "," }
    }' "$f" 2>/dev/null
}

# THE TESTED TREE IS NOT RUN AGAIN. check-push has just failed these items on
# it, so the one fact a verdict lacks is whether the base fails them too. The
# tree is still built and held to --expect, which ties the cause line
# check-push printed to that tree, and the items are still checked against its
# lists; then only the base runs, in the job pool. No stamp line: a merged
# check-push deletes the stamp of its tree before it starts.
#
# With --unrelated it answers another question: is each failure the one the base
# gives as well? tt_unrelated compares what failed, line by line, and the answer
# goes to standard output as tab-separated lines for check-push; everything else
# it says goes to standard error.
#
# Without it, the failed run is not repeated, so whether the host was saturated
# then comes from check-push's cause record of --head: an item whose cause there
# is 부하 and which the base passes is 판정 보류, not a branch defect.
tt_cli_base_verdict() {
  local base="" head="" expect="" secs="" goals="" jobs="4" rc
  local unrel=0 only=0 steps="" logs="" dl=""
  # The verdict needs every item's outcome: no deadline, no early stop.
  TT_DEADLINE=""
  TT_FAIL_FAST=0
  TT_PREFIX="test-tree base-verdict"
  TT_SECVAR="--sections"
  TT_GOALVAR="--goals"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --base) base="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --head) head="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --expect) expect="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --sections) secs="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --goals) goals="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --jobs) jobs="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --unrelated) unrel=1; shift ;;
      --steps) only=1; steps="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --head-logs) only=1; logs="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      --deadline) only=1; dl="${2:-}"; shift 2 || { tt_cli_usage; return 2; } ;;
      *) tt_cli_usage; return 2 ;;
    esac
  done
  if [ "$unrel" = 0 ] && [ "$only" = 1 ]; then
    tt_cli_usage
    return 2
  fi
  if ! tt_is_sha "$base" || ! tt_is_sha "$head" || ! tt_is_sha "$expect"; then
    printf 'test-tree base-verdict: --base·--head·--expect 는 모두 40자 hex 여야 한다\n' >&2
    return 2
  fi
  if [ "$unrel" = 1 ]; then
    if [ -z "$steps" ] && [ -z "$secs" ] && [ -z "$goals" ]; then
      printf 'test-tree base-verdict: --unrelated 는 --steps·--goals·--sections 가 적어도 하나 있어야 한다\n' >&2
      return 2
    fi
    case "$dl" in
      *[!0-9]*)
        printf 'test-tree base-verdict: --deadline %s 는 epoch 초가 아니다\n' "$(printf %q "$dl")" >&2
        return 2
        ;;
    esac
  elif [ -z "$secs" ] && [ -z "$goals" ]; then
    printf 'test-tree base-verdict: --sections 나 --goals 가 적어도 하나 있어야 한다\n' >&2
    return 2
  fi
  case "$jobs" in
    ''|*[!0-9]*|0*)
      printf 'test-tree base-verdict: --jobs %s 는 양의 정수가 아니다\n' "$(printf %q "$jobs")" >&2
      return 2
      ;;
  esac
  # More than the jobs there are is cut to that count by the pool itself.
  [ "${#jobs}" -le 4 ] || jobs=9999
  TT_HINT=""
  if ! tt_items_syntax "$secs" "절" || ! tt_items_syntax "$goals" "목표" || ! tt_items_syntax "$steps" "단계"; then
    printf '%s\n' "$TT_HINT" >&2
    return 2
  fi

  trap 'tt_cleanup' EXIT
  if [ "$unrel" = 1 ]; then
    TT_JOBS="$jobs"
    TT_DEADLINE="$dl"
    {
      tt_verdict_tree "$base" "$head" "$expect" && tt_unrelated "$base" "$steps" "$goals" "$secs" "$logs"
    } >&2
    rc=$?
    [ "$rc" = 0 ] || return "$rc"
    cat "$TT_DIR/unrelated/lines.tsv"
    return 0
  fi
  # A base-verdict called by hand is no part of an attempt's load record.
  unset TT_LOAD_LOG TT_LOAD_ATTEMPT TT_LOAD_PHASE
  tt_verdict_tree "$base" "$head" "$expect" || return "$?"
  printf 'test-tree base-verdict: 시험 트리 — 합침=%s base=%s head=%s tree=%s 절=%s 목표=%s 대역=%s\n' \
    "$TT_OUTCOME" "$base" "$head" "$TT_TREE" "$(tt_or_none "$secs")" "$(tt_or_none "$goals")" "$(tt_doubles)"
  printf 'test-tree base-verdict: 시험 트리는 다시 돌리지 않는다 — check-push 가 이 트리에서 실패시킨 항목을 base 에서만 돌린다\n'

  tt_check_items "$secs" "$goals"
  rc=$?
  if [ "$rc" != 0 ]; then
    printf '%s\n' "$TT_HINT" >&2
    return "$rc"
  fi
  TT_JOBS="$jobs"
  TT_HOLD_ITEMS=$(tt_held_items "$head")
  if ! tt_base_contrast "$base" "$TT_SECTIONS" "$TT_GOALS"; then
    printf 'test-tree base-verdict: 판정 없음 — %s\n' "$TT_BASE_WHY"
    return 6
  fi
  printf 'test-tree base-verdict: 판정=%s\n' "$TT_BASE_VERDICT"
  tt_base_contrast_tail "test-tree base-verdict" "$base"
  return 0
}

# --- self-test ---------------------------------------------------------------

# What every case starts from: no git location, pipeline, check-push, make or
# test-slot variable inherited from whoever ran the self-test.
tt_st_scrub() {
  local v
  for v in $(compgen -e); do
    case "$v" in
      GIT_DIR|GIT_WORK_TREE|GIT_INDEX_FILE|GIT_COMMON_DIR|GIT_OBJECT_DIRECTORY|GIT_ALTERNATE_OBJECT_DIRECTORIES|CC_PIPELINE_*|CHECK_PUSH_*|CC_TEST_TREE_*|CC_CHECK_PUSH_*|CC_TEST_SLOT*|TT_LOAD_LOG|TT_LOAD_ATTEMPT|TT_LOAD_PHASE|MAKEFLAGS|MFLAGS|MAKELEVEL) unset "$v" ;;
    esac
  done
  GIT_CONFIG_GLOBAL=/dev/null
  GIT_CONFIG_NOSYSTEM=1
  export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM
}

# The self-test's own build, run as a separate process so a case can start it
# under a decoy GIT_DIR and an open stdin.
tt_st_probe() {
  tt_st_scrub
  cd "$1" || return 2
  tt_clone || return 2
  tt_build "$2" "$3" || { tt_cleanup; return 2; }
  printf '%s %s %s\n' "$TT_OUTCOME" "$TT_TREE" "$(tt_git log -1 --format=%s HEAD)"
  tt_cleanup
}

tt_self_test() {
  local passed=0 failed=0 T self out rc line W sa sb1 sb2 sm sh shb shn sx tm tb2 th snap1 snap2 log fh v rec stamps before
  local sbf shf tbf thf tbfhn tbfhb after
  ok()  { passed=$((passed + 1)); printf 'PASS: %s\n' "$1"; }
  bad() { failed=$((failed + 1)); printf 'FAIL: %s — %s\n' "$1" "${2:-}" >&2; }
  check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got「$2」 want「$3」"; fi; }
  has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1" "「$3」 없음: $2" ;; esac; }
  hasnt() { case "$2" in *"$3"*) bad "$1" "「$3」 있음: $2" ;; *) ok "$1" ;; esac; }
  self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  . "$(dirname "$self")/wait-fixture.sh"
  tt_st_scrub
  unset CLAUDE_X
  T=$(mktemp -d "${TMPDIR:-/tmp}/test-tree-selftest.XXXXXX") || return 1
  T=$(cd "$T" && pwd)
  mkdir -p "$T/tmp" "$T/bin"
  TMPDIR="$T/tmp"
  export TMPDIR
  sgit() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c init.defaultBranch=master "$@"; }

  # Doubles. Each logs its argv and any caller variable that leaked into it.
  sed "s|@T@|$T|g" > "$T/bin/gate" <<'EOF'
#!/usr/bin/env bash
printf 'argv:%s\n' "$*" >> "@T@/gate.log"
for v in $(compgen -e); do
  case "$v" in CC_PIPELINE_*|CLAUDE*|CC_TEST_TREE_*|CC_CHECK_PUSH_*|CHECK_PUSH_*|TT_LOAD_*|ORCH_ROOT|ROOT) printf 'leak:%s\n' "$v" >> "@T@/gate.log" ;; esac
done
ids=$(sed -n 's/^# --- section: \([^ |]*\) |.*$/\1/p' scripts/test-gate.sh)
case "$1" in
  --list)
    [ ! -f "@T@/gate-list-fail" ] || exit 3
    for id in $ids; do printf '%s # t\n' "$id"; done ;;
  --sections)
    [ ! -f "@T@/break-alternates" ] || rm -f .git/objects/info/alternates
    # The tree this run had checked out, on a line of its own so the argv
    # lines read as before.
    printf 'run-tree:%s\n' "$(git rev-parse 'HEAD^{tree}' 2>/dev/null)" >> "@T@/gate.log"
    rc=0
    n=0
    failed=""
    for id in $ids; do
      case ",$2," in *",$id,"*) printf 'GATE-RUN %s\n' "$id"; n=$((n + 1)); bash "sections/$id.sh" || { rc=1; failed="${failed:+$failed,}$id"; } ;; esac
    done
    # A lane-only failure: with the marker file, a run whose TMPDIR is a job
    # pool lane's fails, as a section that depends on the lane's path would.
    if [ -f "@T@/lane-fail" ]; then
      case "${TMPDIR:-}" in */pool/job-*) printf 'FAIL: 레인 TMPDIR 에서만 실패\n'; rc=1 ;; esac
    fi
    [ -z "$failed" ] || printf 'test-gate: 실패한 절만 다시 — bash scripts/test-gate.sh --sections %s\n' "$failed"
    # As the suite's verdict does, a red run closes with a path mktemp drew.
    [ "$rc" = 0 ] || printf 'test-gate: 캡처 — %s (`--oracle-judge %s`)\n' "$TMPDIR/cc-gate-oracle.aB3dEf" "$TMPDIR/cc-gate-oracle.aB3dEf"
    [ "$rc" != 0 ] || printf 'test-gate: %s passed, 0 failed\n' "$n"
    exit "$rc" ;;
esac
EOF
  sed "s|@T@|$T|g" > "$T/bin/make" <<'EOF'
#!/usr/bin/env bash
printf 'argv:%s|MAKEFLAGS=%s|MFLAGS=%s|MAKELEVEL=%s\n' "$*" "${MAKEFLAGS-unset}" "${MFLAGS-unset}" "${MAKELEVEL-unset}" >> "@T@/make.log"
for v in $(compgen -e); do
  case "$v" in CC_PIPELINE_*|CLAUDE*|CC_TEST_TREE_*|CC_CHECK_PUSH_*|CHECK_PUSH_*|TT_LOAD_*|ORCH_ROOT|ROOT) printf 'leak:%s\n' "$v" >> "@T@/make.log" ;; esac
done
if [ "$*" = "-s --no-print-directory print-rest-goals" ]; then
  [ -f goals.txt ] || exit 2
  cat goals.txt goals-m.txt 2>/dev/null
  exit 0
fi
printf 'run-tree:%s\n' "$(git rev-parse 'HEAD^{tree}' 2>/dev/null)" >> "@T@/make.log"
printf 'MAKE-RUN %s\n' "$*"
rc=0
for g in "$@"; do
  case "$g" in -*) continue ;; esac
  f="goals.d/${g//\//_}.sh"
  if [ -f "$f" ]; then bash "$f" || rc=1; fi
done
exit "$rc"
EOF
  sed "s|@T@|$T|g" > "$T/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf 'argv:%s\n' "$*" >> "@T@/gh.log"
case "$*" in
  *" --json jobs "*) cat "@T@/gh-jobs" ;;
  *" --log"*)
    if [ -f "@T@/gh-log-fail" ]; then cat "@T@/gh-log-fail" >&2; exit 1; fi
    cat "@T@/gh-log" ;;
  "api "*) cat "@T@/gh-tree" ;;
  *) exit 9 ;;
esac
EOF
  chmod +x "$T/bin/gate" "$T/bin/make" "$T/bin/gh"

  # The fixture history. master: A - B1 - B2 - M, where B1 adds the goal list
  # and M adds section s2 (in front of s1) and goal gm. Branches: H and HB from
  # B1, HN (no goal list: an old head) and X (conflicts with B1) from A. BF
  # from B1 is a base that fails section s3 and goal g2 itself, and HF on top
  # of it adds section h3, which BF does not have.
  W="$T/work"
  sgit init -q --bare "$T/origin.git"
  mkdir -p "$W/scripts" "$W/sections" "$W/goals.d"
  (
    cd "$W" || exit 1
    sgit init -q
    sgit remote add origin "$T/origin.git"
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# f1\n# f2\n# f3\n# f4\n# f5\n# f6\n# end\n' > scripts/test-gate.sh
    printf '[ "$(cat tracked.txt)" = orig ] && [ ! -e rows.txt ] && [ ! -e junk.log ]\n' > sections/s1.sh
    printf 'orig\n' > tracked.txt
    printf '*.log\n' > .gitignore
    sgit add -A && sgit commit -q -m A
    sgit branch -q a
    printf 'run/scripts/x.sh\ng1\ng2\n' > goals.txt
    printf 'b1\n' > base1.txt
    sgit add -A && sgit commit -q -m B1
    sgit branch -q b1
    printf 'b2\n' > base2.txt
    sgit add -A && sgit commit -q -m B2
    sgit branch -q b2
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s2 | group: g | covers: x | anchors: y ---\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# f1\n# f2\n# f3\n# f4\n# f5\n# f6\n# end\n' > scripts/test-gate.sh
    printf 'printf "changed\\n" > tracked.txt\nprintf "r\\n" >> rows.txt\nprintf "x\\n" > junk.log\n' > sections/s2.sh
    printf 'gm\n' > goals-m.txt
    sgit add -A && sgit commit -q -m M
    sgit checkout -q -b h b1
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# f1\n# f2\n# f3\n# f4\n# f5\n# f6\n# end\n# --- section: h1 | group: g | covers: x | anchors: y ---\n' > scripts/test-gate.sh
    printf 'exit 0\n' > sections/h1.sh
    printf 'h\n' > h.txt
    sgit add -A && sgit commit -q -m H
    sgit checkout -q -b hb b1
    printf 'exit 1\n' > goals.d/g2.sh
    sgit add -A && sgit commit -q -m HB
    sgit checkout -q -b hn a
    printf 'hn\n' > hn.txt
    sgit add -A && sgit commit -q -m HN
    sgit checkout -q -b x a
    printf 'other\n' > base1.txt
    sgit add -A && sgit commit -q -m X
    sgit checkout -q -b bf b1
    mkdir -p goals.d
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# --- section: s3 | group: g | covers: x | anchors: y ---\n# f1\n# f2\n# f3\n# f4\n# f5\n# f6\n# end\n' > scripts/test-gate.sh
    printf 'exit 1\n' > sections/s3.sh
    printf 'exit 1\n' > goals.d/g2.sh
    sgit add -A && sgit commit -q -m BF
    sgit checkout -q -b hf bf
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# --- section: s3 | group: g | covers: x | anchors: y ---\n# --- section: h3 | group: g | covers: x | anchors: y ---\n# f1\n# f2\n# f3\n# f4\n# f5\n# f6\n# end\n' > scripts/test-gate.sh
    printf 'exit 1\n' > sections/h3.sh
    sgit add -A && sgit commit -q -m HF
    sgit checkout -q h
    sgit push -q origin master h hb hn x
  ) > /dev/null 2>&1 || { bad "픽스처 준비" "git 실패"; rm -rf "$T"; return 1; }
  sa=$(cd "$W" && git rev-parse a)
  sb1=$(cd "$W" && git rev-parse b1)
  sb2=$(cd "$W" && git rev-parse b2)
  sm=$(cd "$W" && git rev-parse master)
  sh=$(cd "$W" && git rev-parse h)
  shb=$(cd "$W" && git rev-parse hb)
  shn=$(cd "$W" && git rev-parse hn)
  sx=$(cd "$W" && git rev-parse x)
  th=$(cd "$W" && git rev-parse "h^{tree}")
  tm=$(cd "$W" && git merge-tree --write-tree "$sm" "$sh")
  tb2=$(cd "$W" && git merge-tree --write-tree "$sb2" "$sh")
  sbf=$(cd "$W" && git rev-parse bf)
  shf=$(cd "$W" && git rev-parse hf)
  tbf=$(cd "$W" && git rev-parse "bf^{tree}")
  thf=$(cd "$W" && git rev-parse "hf^{tree}")
  tbfhn=$(cd "$W" && git merge-tree --write-tree "$sbf" "$shn")
  tbfhb=$(cd "$W" && git merge-tree --write-tree "$sbf" "$shb")
  : "$sa"

  # A caller snapshot: refs, HEAD, index and loose objects.
  snap() { (cd "$1" && git for-each-ref && git rev-parse HEAD && cksum < "$(git rev-parse --git-dir)/index" && git count-objects); }

  # --- F1 합침 -----------------------------------------------------------------
  snap1=$(snap "$W")
  out=$( (cd "$W" && tt_clone && tt_build "$sm" "$sh" && printf '%s %s %s\n' "$TT_OUTCOME" "$TT_TREE" "$(tt_git log -1 --format='%s %P' HEAD)"; rc=$?; tt_cleanup; exit $rc) )
  rc=$?
  check "F1 합침: 결과와 트리, 부모 순서 (base, head), 메시지 test-tree" "$rc $out" "0 합침 $tm test-tree $sm $sh"
  sgit clone -q "$T/origin.git" "$T/indep" > /dev/null 2>&1
  (cd "$T/indep" && sgit checkout -q --detach "$sm" && sgit merge -q --no-ff --no-edit "$sh") > /dev/null 2>&1
  check "F1 합침: 다른 복제본의 git merge --no-ff 와 같은 트리" "$(cd "$T/indep" && git rev-parse 'HEAD^{tree}')" "$tm"
  if [ "$tm" != "$th" ]; then ok "F1 합침: 트리가 head 트리와 다르다"; else bad "F1 합침: 트리가 head 트리와 다르다" "$tm"; fi
  snap2=$(snap "$W")
  check "F1 호출자의 ref·HEAD·인덱스·느슨한 객체가 그대로다" "$snap2" "$snap1"
  mkdir -p "$T/decoy"
  (cd "$T/decoy" && sgit init -q && printf 'd\n' > d && sgit add d && sgit commit -q -m d) > /dev/null 2>&1
  snap1=$(snap "$T/decoy")
  mkfifo "$T/fifo"
  exec 7<> "$T/fifo"
  out=$(GIT_DIR="$T/decoy/.git" GIT_WORK_TREE="$T/decoy" GIT_INDEX_FILE="$T/decoy/.git/index" bash "$self" --self-test-probe "$W" "$sm" "$sh" <&7 2>&1)
  rc=$?
  exec 7>&-
  rm -f "$T/fifo"
  check "F1 미끼 GIT_DIR 와 열린 표준 입력 아래에서도 합침이 끝난다" "$rc $out" "0 합침 $tm test-tree"
  check "F1 미끼 저장소의 ref·인덱스·객체가 그대로다" "$(snap "$T/decoy")" "$snap1"

  # --- F2 조상 / F3 충돌 / F4 없는 객체 ---------------------------------------
  out=$( (cd "$W" && tt_clone && tt_build "$sb1" "$sh" && printf '%s %s' "$TT_OUTCOME" "$TT_TREE"; rc=$?; tt_cleanup; exit $rc) )
  check "F2 조상: 트리가 head 트리와 같다" "$out" "조상 $th"
  : > "$T/gate.log"
  out=$( (cd "$W" && tt_clone && tt_build "$sm" "$sx" && printf '%s %s' "$TT_OUTCOME" "$TT_CONFLICTS"; rc=$?; tt_cleanup; exit $rc) )
  check "F3 충돌: 결과와 경로" "$out" "충돌 base1.txt"
  check "F3 충돌: 아무것도 돌리지 않는다" "$(cat "$T/gate.log")" ""
  out=$( (cd "$W" && tt_clone; tt_build 0123456789abcdef0123456789abcdef01234567 "$sh"; rc=$?; printf '%s %s' "$rc" "${TT_OUTCOME:-none}"; tt_cleanup) )
  check "F4 base 가 없으면 4 이고 충돌이 아니다" "$out" "4 none"
  out=$( (cd "$W" && tt_clone; tt_build "$sm" 0123456789abcdef0123456789abcdef01234567; rc=$?; printf '%s %s' "$rc" "${TT_OUTCOME:-none}"; tt_cleanup) )
  check "F4 head 가 없으면 4 이고 충돌이 아니다" "$out" "4 none"

  # --- F5 FETCH_HEAD ----------------------------------------------------------
  (cd "$W" && sgit fetch -q --no-tags --refmap= origin refs/heads/master) > /dev/null 2>&1
  out=$( (cd "$W" && tt_base_from_fetch_head master; rc=$?; printf '%s %s %s' "$rc" "$TT_BASE" "${TT_FETCH%%T*}") 2>&1)
  case "$out" in "0 $sm "20*) ok "F5 --refmap= fetch 의 신선한 줄을 받는다" ;; *) bad "F5 --refmap= fetch 의 신선한 줄을 받는다" "$out" ;; esac
  fh="$W/.git/FETCH_HEAD"
  touch -t 202001010000 "$fh"
  out=$( (cd "$W" && tt_base_from_fetch_head master; printf '%s' "$?") 2>&1)
  has "F5 나이를 먹은 FETCH_HEAD 는 4 이고 fetch 를 이름 댄다" "$out" "git fetch --no-tags --refmap= origin refs/heads/master"
  case "$out" in *4) ok "F5 오래됨 → 4" ;; *) bad "F5 오래됨 → 4" "$out" ;; esac
  out=$( (cd "$W" && tt_base_from_fetch_head master quiet 2> "$T/fh-quiet.err"; printf '%s|%s|%s' "$?" "$TT_FH_WHY" "$(cat "$T/fh-quiet.err")") )
  check "F5 조용한 호출은 오래됨에 4 이고 표준 오류가 비며 사유를 TT_FH_WHY 에 남긴다" "$out" "4|FETCH_HEAD 가 10분보다 오래됨|"
  out=$( (cd "$W" && tt_fetch_base master; rc=$?; tt_base_from_fetch_head master; printf '%s %s %s' "$rc" "$?" "$TT_BASE") 2>&1)
  check "F5 tt_fetch_base 는 닿는 origin 에서 0 이고 FETCH_HEAD 를 새로 쓴다" "$out" "0 0 $sm"
  (cd "$W" && git remote set-url origin "$T/nowhere.git")
  out=$( (cd "$W" && tt_fetch_base master; printf 'rc=%s' "$?") 2>&1)
  (cd "$W" && git remote set-url origin "$T/origin.git")
  has "F5 tt_fetch_base 는 닿지 않는 origin 에서 다시 받지 못했다 줄을 낸다" "$out" "test-tree: 베이스 master 를 다시 받지 못했다 — git fetch 종료 "
  case "$out" in *rc=4) ok "F5 tt_fetch_base 실패 → 4" ;; *) bad "F5 tt_fetch_base 실패 → 4" "$out" ;; esac
  printf '%s\t\tbranch '"'"'other'"'"' of %s\n' "$sm" "$T/origin.git" > "$fh"
  out=$( (cd "$W" && tt_base_from_fetch_head master > /dev/null 2>&1; printf '%s' "$?") )
  check "F5 다른 브랜치 → 4" "$out" "4"
  printf '%s\t\tbranch '"'"'master'"'"' of /elsewhere/origin.git\n' "$sm" > "$fh"
  out=$( (cd "$W" && tt_base_from_fetch_head master > /dev/null 2>&1; printf '%s' "$?") )
  check "F5 다른 URL → 4" "$out" "4"
  printf '%s\tnot-for-merge\tbranch '"'"'master'"'"' of %s/\n' "$sm" "$T/origin.git" > "$fh"
  out=$( (cd "$W" && tt_base_from_fetch_head master > /dev/null 2>&1; printf '%s %s' "$?" "$TT_BASE") )
  check "F5 not-for-merge 와 끝 / 를 받는다" "$out" "0 $sm"
  printf '%s\t\tbranch '"'"'h'"'"' of %s\n%s\tnot-for-merge\tbranch '"'"'master'"'"' of %s\n' "$sh" "$T/origin.git" "$sm" "$T/origin.git" > "$fh"
  out=$( (cd "$W" && tt_base_from_fetch_head master > /dev/null 2>&1; printf '%s %s' "$?" "$TT_BASE") )
  check "F5 원격 전체 fetch 꼴 여러 줄에서 master 줄을 받는다" "$out" "0 $sm"
  (cd "$W" && git remote set-url origin 'https://user:tok@host.invalid/o/r.git')
  printf '%s\t\tbranch '"'"'master'"'"' of https://host.invalid/o/r\n' "$sm" > "$fh"
  out=$( (cd "$W" && tt_base_from_fetch_head master; printf 'rc=%s %s' "$?" "$TT_BASE") 2>&1)
  check "F5 자격이 든 origin 과 자격 없는 줄을 같은 URL 로 받는다" "$out" "rc=0 $sm"
  printf '%s\t\tbranch '"'"'other'"'"' of https://host.invalid/o/r\n' "$sm" > "$fh"
  out=$( (cd "$W" && tt_base_from_fetch_head master; printf 'rc=%s' "$?") 2>&1)
  hasnt "F5 자격 문자열은 출력 어디에도 없다" "$out" "tok"
  (cd "$W" && git remote set-url origin "$T/origin.git")
  out=$( (cd "$W" && tt_base_from_fetch_head 'a..b' > /dev/null 2>&1; printf '%s' "$?") )
  check "F5 형식이 틀린 브랜치 이름 → 2" "$out" "2"

  # --- F6 항목 ----------------------------------------------------------------
  export CC_TEST_TREE_GATE="$T/bin/gate" CC_TEST_TREE_MAKE="$T/bin/make"
  items() {  # <secs> <goals> → "<rc>|<missing>|<hint>"
    (cd "$W" && tt_clone > /dev/null && tt_build "$sm" "$sh" && { tt_check_items "$1" "$2"; printf '%s|%s|%s' "$?" "$TT_MISSING" "$TT_HINT"; }; tt_cleanup)
  }
  : > "$T/gate.log"
  out=$(items s9 "")
  has "F6 모르는 절 → 1" "$out" "1|s9|test-tree: 모르는 절 s9"
  hasnt "F6 모르는 절에 게이트 대역이 --sections 로 불리지 않는다" "$(cat "$T/gate.log")" "--sections"
  out=$(items "" g9)
  has "F6 print-rest-goals 에 없는 목표 → 1" "$out" "1|g9|test-tree: 모르는 목표 g9"
  out=$(items "" scripts/x.sh)
  has "F6 scripts/x.sh 는 run/scripts/x.sh 를 이름 댄다" "$out" "1|scripts/x.sh|test-tree: 목표 scripts/x.sh 는 없다 — run/scripts/x.sh 를 뜻했다면 그 이름을 쓴다"
  out=$(items g1 "")
  has "F6 목표를 절로 주면 목표 쪽 이름을 댄다" "$out" "--goals 로 준다"
  out=$(items "" s1)
  has "F6 절을 목표로 주면 절 쪽 이름을 댄다" "$out" "--sections 로 준다"
  : > "$T/make.log"
  out=$(items "" -k)
  case "$out" in 2\|*) ok "F6 -k 목표 → 형식 오류" ;; 1\|*) ok "F6 -k 목표 → 모르는 항목" ;; *) bad "F6 -k 목표는 거절된다" "$out" ;; esac
  hasnt "F6 -k 목표에 make 대역이 목표로 불리지 않는다" "$(cat "$T/make.log")" "argv:--no-print-directory"
  for v in 'a b' 'x=y' 'a$b' 'a,,b' ',a' 'a,'; do
    out=$(items "$v" "")
    case "$out" in 2\|*) ok "F6 형식 오류 $(printf %q "$v") → 2" ;; *) bad "F6 형식 오류 $(printf %q "$v") → 2" "$out" ;; esac
  done
  : > "$T/gate.log"
  touch "$T/gate-list-fail"
  out=$(items s1 "")
  rm -f "$T/gate-list-fail"
  has "F6 --list 실패 → 1, 목록 불가" "$out" "1|s1|test-tree: 목록 불가 — 이 트리의 test-gate.sh 로 절을 나열할 수 없다"
  hasnt "F6 --list 실패에 --sections 를 부르지 않는다" "$(cat "$T/gate.log")" "--sections"
  : > "$T/gate.log"
  : > "$T/make.log"
  out=$(cd "$W" && CC_PIPELINE_RUN_ID=x CLAUDE_X=y CHECK_PUSH_SECTIONS=z CHECK_PUSH_JOBS=1 MAKEFLAGS=-k MFLAGS=-k MAKELEVEL=3 bash -c '
    . "$1"; cd "$2" && tt_clone > /dev/null && tt_build "$3" "$4" && tt_check_items "h1,s1" "g2,g1" && printf "%s|%s\n" "$TT_SECTIONS" "$TT_GOALS" && tt_run_items "$TT_SECTIONS" "$TT_GOALS" > /dev/null; printf "rc=%s\n" "$?"; tt_cleanup' _ "$self" "$W" "$sm" "$sh")
  has "F6 절은 파일 순서로 정렬되고 둘 다 돈다" "$out" "s1,h1|g2,g1
rc=0"
  check "F6 --sections 는 한 번, 파일 순서" "$(grep -c -- '--sections' "$T/gate.log")|$(grep -- '--sections' "$T/gate.log")" "1|argv:--sections s1,h1"
  log=$(cat "$T/make.log")
  has "F6 목표는 make --no-print-directory g2 g1 한 번, 세 make 변수가 비었다" "$log" "argv:--no-print-directory g2 g1|MAKEFLAGS=|MFLAGS=|MAKELEVEL="
  hasnt "F6 게이트 대역과 make 대역에 호출자 변수가 새지 않는다" "$(cat "$T/gate.log" "$T/make.log")" "leak:"
  # The pool serves check-push's lanes and the repro command's single-lane
  # rerun; tt_run_items here runs the items one call each whatever the
  # caller's environment says.
  : > "$T/gate.log"
  : > "$T/make.log"
  out=$(cd "$W" && CHECK_PUSH_JOBS=4 TT_JOBS=4 bash -c '
    . "$1"; cd "$2" && tt_clone > /dev/null && tt_build "$3" "$4" && tt_check_items "h1,s1" "g2,g1" && tt_run_items "$TT_SECTIONS" "$TT_GOALS" > /dev/null; printf "rc=%s|%s\n" "$?" "$TT_JOBS_USED"; tt_cleanup' _ "$self" "$W" "$sm" "$sh")
  check "F6 환경의 CHECK_PUSH_JOBS·TT_JOBS 로는 풀이 켜지지 않는다" "$out|$(grep -c -- '--sections' "$T/gate.log")|$(grep -c 'argv:--no-print-directory' "$T/make.log")" "rc=0|1|1|1"

  # --- F11 절+베이스 -----------------------------------------------------------
  : > "$T/gate.log"
  out=$( (cd "$W" && tt_clone && tt_build "$sm" "$sh" && tt_base_added_ids "$sm" "$sh" && printf '%s' "$TT_ADDED"; tt_cleanup) )
  check "F11 base 가 더한 절만 절+베이스 (head 의 h1 은 빠짐)" "$out" "s2"
  check "F11 절+베이스는 돌리지 않는다" "$(cat "$T/gate.log")" ""
  out=$( (cd "$W" && tt_clone && tt_build "$sb1" "$sh" && tt_base_added_ids "$sb1" "$sh" && printf '%s %s' "$TT_OUTCOME" "$TT_ADDED"; tt_cleanup) )
  check "F11 조상이면 head 가 절을 더했어도 없음" "$out" "조상 없음"

  # --- F7 / F8 / F10 repro ------------------------------------------------------
  repro() { (cd "$W" && bash "$self" repro "$@" 2>&1); }
  out=$(repro --base "$sb2" --head "$sh" --expect "$tb2" --sections s1)
  rc=$?
  has "F7 끝이 B 를 지나도 repro 는 merge(B, head) 를 만든다" "$rc $out" "tree=$tb2"
  if [ "$tb2" != "$tm" ]; then ok "F7 merge(B, head) 는 merge(끝, head) 와 다르다"; else bad "F7 merge(B, head) 는 merge(끝, head) 와 다르다" "$tb2"; fi
  : > "$T/gate.log"
  out=$(repro --base "$sb2" --head "$sh" --expect "$tm" --sections s1)
  rc=$?
  check "F7 --expect 불일치 → 5" "$rc" "5"
  check "F7 --expect 불일치에 아무것도 돌지 않는다" "$(cat "$T/gate.log")" ""

  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s2,s1 --goals gm)
  rc=$?
  check "F8 트리 차이: 종료 0" "$rc" "0"
  has "F8 트리 차이: 판정" "$out" "test-tree repro: 판정=트리 차이"
  has "F8 트리 차이: head 에 없는 절과 목표를 빼고 나열한다" "$out" "test-tree repro: 헤드에 없는 항목=s2,gm"
  has "F8 트리 차이: 거르지 않은 base 상태 읽기" "$out" "gh run list --repo Nharu/cc-cmds --commit $sm --json workflowName,conclusion,databaseId — 워크플로마다"
  rec="test-tree repro: 시험 트리 — 합침=합침 base=$sm base출처=지정 head=$sh tree=$tm 절=s2,s1 목표=gm 절+베이스=없음 fetch=없음 대역=CC_TEST_TREE_GATE,CC_TEST_TREE_MAKE"
  has "F8 기록 줄" "$out" "$rec"
  case "$out" in "$rec"*GATE-RUN*) ok "F8 기록 줄이 첫 실행보다 먼저 나오고 실패 뒤에도 남는다" ;; *) bad "F8 기록 줄이 첫 실행보다 먼저 나오고 실패 뒤에도 남는다" "$out" ;; esac
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s1)
  has "F8 s1 만 → 재현 불가" "$out" "판정=재현 불가"
  has "F8 재현 불가는 목록 전체로 다시 돌리라고 안내한다" "$out" "ci-base 가 찍은 목록 전체로 다시 돌린다"
  has "F8 통과한 절은 레인에서 한 번 더 돈다" "$out" "test-tree repro: 레인 재실행 — 절=s1 를 잡 풀의 레인 하나로 한 번 더 돈다"
  has "F8 레인도 통과하면 판정 줄 옆에 레인 TMPDIR 를 적는다" "$out" "판정=재현 불가 레인 TMPDIR=/"
  out=$(repro --base "$sm" --head "$shb" --expect "$(cd "$W" && git merge-tree --write-tree "$sm" "$shb")" --goals g2)
  has "F8 head 쪽 결함 → 브랜치 결함" "$out" "판정=브랜치 결함"
  hasnt "F8 목표만 준 실행은 레인에서 다시 돌지 않는다" "$out" "레인 재실행"
  : > "$T/gate.log"
  out=$(repro --base "$sb1" --head "$sh" --expect "$th" --sections s1)
  check "F8 조상은 head 단계 없이 합친 트리와 레인에서 한 번씩 돈다 (견적 호출 하나)" \
    "$(grep -c '^argv:--sections' "$T/gate.log")|$(grep -c '^argv:--estimate' "$T/gate.log")" "2|1"
  has "F8 조상 통과 → 재현 불가" "$out" "합침=조상"

  # --- F12 환경 차이 -------------------------------------------------------------
  # The gate double fails only under a job pool lane's TMPDIR while the marker
  # is there: the direct run passes, the lane fails.
  touch "$T/lane-fail"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s1)
  rc=$?
  check "F12 레인에서만 실패해도 종료 0" "$rc" "0"
  has "F12 판정=환경 차이와 레인 TMPDIR" "$out" "test-tree repro: 판정=환경 차이 레인 TMPDIR=/"
  has "F12 레인의 TMPDIR·XDG_STATE_HOME 과 실패한 절" "$out" "/pool/job-0/state 실패한 절=s1"
  has "F12 결함으로 보고하라고 안내한다" "$out" "check-push 를 다시 돌리지 말고 결함으로 보고한다"
  hasnt "F12 head 단계는 건너뛴다" "$out" "헤드에 없는 항목="
  has "F12 도장 줄은 그대로 낸다" "$out" "test-tree repro: 도장:"
  out=$(repro --base "$sb1" --head "$sh" --expect "$th" --sections s1)
  has "F12 조상 갈래도 환경 차이" "$out" "합침=조상"
  has "F12 조상 갈래의 판정" "$out" "판정=환경 차이"
  rm -f "$T/lane-fail"
  out=$(repro --base "$sm" --head "$shn" --expect "$(cd "$W" && git merge-tree --write-tree "$sm" "$shn")" --sections s2,s1 --goals g1)
  rc=$?
  check "F8 head 의 print-rest-goals 실패 → 6" "$rc" "6"
  has "F8 head 목록 불가 문면" "$out" "판정 없음 — head 트리에서 항목을 나열할 수 없다"
  hasnt "F8 head 목록 불가에 트리 차이를 찍지 않는다" "$out" "트리 차이"
  : > "$T/make.log"
  out=$(repro --base "$sm" --head "$shn" --expect "$(cd "$W" && git merge-tree --write-tree "$sm" "$shn")" --sections s2,s1)
  rc=$?
  check "F8 --sections 만이면 print-rest-goals 없는 head 에서도 판정한다" "$rc" "0"
  has "F8 --sections 만인 repro 의 판정" "$out" "판정=트리 차이"
  hasnt "F8 --sections 만이면 head 의 print-rest-goals 를 부르지 않는다" "$(cat "$T/make.log")" "print-rest-goals"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s2 --goals gm)
  rc=$?
  check "F8 head 에 남는 항목이 없으면 6" "$rc" "6"
  has "F8 남는 항목 없음 문면" "$out" "판정 없음 — head 에 남는 항목이 없다 (헤드에 없는 항목=s2,gm)"
  touch "$T/break-alternates"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s2,s1)
  rc=$?
  rm -f "$T/break-alternates"
  check "F8 head 를 꺼낼 수 없으면 6" "$rc" "6"
  has "F8 꺼내기 실패 문면" "$out" "판정 없음 — head 를 꺼낼 수 없다"
  hasnt "F8 꺼내기 실패에 트리 차이를 찍지 않는다" "$out" "트리 차이"
  out=$(repro --base "$sm" --head "$sx" --expect "$tm" --sections s1)
  check "repro 충돌 → 3" "$?" "3"
  out=$(repro --base 0123456789abcdef0123456789abcdef01234567 --head "$sh" --expect "$tm" --sections s1)
  rc=$?
  check "repro 없는 객체 → 4" "$rc" "4"
  has "repro 없는 객체는 --refmap= fetch 를 이름 댄다" "$out" "git fetch --no-tags --refmap= origin 0123456789abcdef0123456789abcdef01234567"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm")
  check "repro 항목이 없으면 2" "$?" "2"
  out=$(repro --base "${sm%?}" --head "$sh" --expect "$tm" --sections s1)
  check "repro 짧은 sha → 2" "$?" "2"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s9)
  check "repro 모르는 항목 → 1" "$?" "1"

  # --- F36 base 대조: repro 의 두 판정 자리 -------------------------------------
  out=$(repro --base "$sbf" --head "$shf" --expect "$thf" --goals g2)
  rc=$?
  check "F36 repro 조상 실패 + base 도 실패: 종료 0" "$rc" "0"
  has "F36 repro 조상 실패 + base 도 실패 → 기존 결함" "$out" "test-tree repro: 판정=기존 결함"
  has "F36 repro 조상의 base 대조 항목 줄" "$out" "test-tree repro: 기존 결함 항목=g2"
  out=$(repro --base "$sbf" --head "$shb" --expect "$tbfhb" --goals g2)
  rc=$?
  has "F36 repro 합침 head 단독 실패 + base 실패 → 기존 결함" "$rc $out" "test-tree repro: 판정=기존 결함"
  has "F36 repro 합침도 head 단계를 먼저 돈다" "$out" "test-tree repro: 헤드에 없는 항목=없음"
  has "F36 repro 기존 결함에 base 상태 읽기와 안내" "$out" "test-tree repro: base 상태 — gh run list --repo Nharu/cc-cmds --commit $sbf"

  # --- F37 base-verdict --------------------------------------------------------
  # The tested tree is never run: every run the doubles record carries the
  # base's tree.
  bv() { (cd "$W" && bash "$self" base-verdict "$@" 2>&1); }
  runs_on() { cat "$T/gate.log" "$T/make.log" | grep -c "^run-tree:$1$"; }
  : > "$T/gate.log"; : > "$T/make.log"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf" --goals g2)
  rc=$?
  check "F37 조상, base 도 실패: 종료 0" "$rc" "0"
  has "F37 조상, base 도 실패: 시험 트리 줄과 다시 돌리지 않는다는 줄" "$out" "test-tree base-verdict: 시험 트리 — 합침=조상 base=$sbf head=$shf tree=$thf 절=없음 목표=g2 대역=CC_TEST_TREE_GATE,CC_TEST_TREE_MAKE
test-tree base-verdict: 시험 트리는 다시 돌리지 않는다 — check-push 가 이 트리에서 실패시킨 항목을 base 에서만 돌린다"
  has "F37 조상, base 도 실패: base 실행 줄" "$out" "test-tree base-verdict: base 실행 — 절=없음 목표=g2"
  has "F37 조상, base 도 실패: 항목 줄 셋, 판정, base 상태가 차례로" "$out" "test-tree base-verdict: base 에 없는 항목=없음
test-tree base-verdict: 기존 결함 항목=g2
test-tree base-verdict: 브랜치 결함 항목=없음
test-tree base-verdict: 판정=기존 결함
test-tree base-verdict: base 상태 — gh run list --repo Nharu/cc-cmds --commit $sbf"
  has "F37 조상, base 도 실패: 결함으로 보고하라는 안내" "$out" "test-tree base-verdict: 기존 결함 항목은 base 에서도 같이 실패한다 — 이 브랜치가 만든 실패가 아니다."
  check "F37 조상, base 도 실패: --expect 트리에서 0회, base 트리에서 1회" "$(runs_on "$thf")|$(runs_on "$tbf")" "0|1"
  hasnt "F37 도장 줄을 내지 않는다" "$out" "도장:"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf" --goals g1)
  rc=$?
  has "F37 조상, base 통과 → 브랜치 결함" "$rc $out" "0 "
  has "F37 조상, base 통과: 판정" "$out" "test-tree base-verdict: 판정=브랜치 결함"
  has "F37 조상, base 통과: 브랜치 결함 항목" "$out" "test-tree base-verdict: 브랜치 결함 항목=g1"
  hasnt "F37 조상, base 통과: base 상태 줄이 없다" "$out" "base 상태 —"
  : > "$T/gate.log"; : > "$T/make.log"
  out=$(bv --base "$sbf" --head "$shn" --expect "$tbfhn" --sections s1,s3)
  rc=$?
  has "F37 합침, 절 하나만 base 실패: 판정" "$rc $out" "test-tree base-verdict: 판정=브랜치 결함·기존 결함"
  has "F37 합침, 절 하나만 base 실패: 두 항목 줄이 각 절을 이름 댄다" "$out" "test-tree base-verdict: 기존 결함 항목=s3
test-tree base-verdict: 브랜치 결함 항목=s1"
  has "F37 합침: 시험 트리 줄" "$out" "합침=합침 base=$sbf head=$shn tree=$tbfhn"
  check "F37 합침: --expect 트리에서 0회" "$(runs_on "$tbfhn")" "0"
  out=$(bv --base "$sbf" --head "$shn" --expect "$tbfhn" --sections s1,s3 --goals g1,g2 --jobs 2)
  has "F37 절과 목표가 섞이면 단계 표기로 이름 댄다" "$out" "test-tree base-verdict: 기존 결함 항목=절=s3 목표=g2
test-tree base-verdict: 브랜치 결함 항목=절=s1 목표=g1"
  # An item whose last recorded cause is 부하 and which the base passes is held
  # back. The first line of an attempt counts, and the latest attempt.
  mkdir -p "$W/.git/cc-cmds-check-push-cause"
  printf '항목\t%s\t%s\t%s\tx\n' 200-1 s1 부하 200-1 s1 코드 100-9 s1 코드 200-1 s3 부하 200-1 g1 부하 300-1 g1 코드 \
    > "$W/.git/cc-cmds-check-push-cause/$shn"
  out=$(bv --base "$sbf" --head "$shn" --expect "$tbfhn" --sections s1,s3 --goals g1,g2 --jobs 2)
  has "F37 부하로 실패하고 base 가 통과한 항목은 판정 보류다" "$? $out" "test-tree base-verdict: 기존 결함 항목=절=s3 목표=g2
test-tree base-verdict: 브랜치 결함 항목=g1
test-tree base-verdict: 판정 보류 항목=s1 (실패한 실행은 포화 중이었다)
test-tree base-verdict: 판정=브랜치 결함·기존 결함·보류"
  printf '항목\t200-1\t%s\t부하\tx\n' g1 h3 > "$W/.git/cc-cmds-check-push-cause/$shf"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf" --goals g1)
  has "F37 보류 항목만 있으면 판정=보류" "$? $out" "0 "
  has "F37 보류 항목만 있을 때의 판정 줄" "$out" "test-tree base-verdict: 브랜치 결함 항목=없음
test-tree base-verdict: 판정 보류 항목=g1 (실패한 실행은 포화 중이었다)
test-tree base-verdict: 판정=보류"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf" --sections h3)
  has "F37 base 에 없는 항목은 부하로 실패했어도 브랜치 결함이다" "$out" "test-tree base-verdict: 판정=브랜치 결함"
  hasnt "F37 base 에 없는 항목은 보류하지 않는다" "$out" "보류"
  rm -rf "$W/.git/cc-cmds-check-push-cause"
  # check-push's stop conditions do not reach the base verdict: the same
  # mixed case under a one-second budget and an early stop names the same
  # items and leaves nothing unfinished.
  out=$(CC_PIPELINE_RUN_ID=f37 CHECK_PUSH_FAIL_FAST=1 CHECK_PUSH_BUDGET_SECS=1 \
    bv --base "$sbf" --head "$shn" --expect "$tbfhn" --sections s1,s3 --goals g1,g2 --jobs 2)
  has "F37 시간 예산과 조기 종료 변수 아래서도 base 판정은 그대로다" "$out" "test-tree base-verdict: 기존 결함 항목=절=s3 목표=g2
test-tree base-verdict: 브랜치 결함 항목=절=s1 목표=g1"
  hasnt "F37 base 판정은 끝나지 않은 항목을 남기지 않는다" "$out" "끝나지 않은 항목"
  : > "$T/gate.log"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf" --sections h3)
  rc=$?
  has "F37 base 에 없는 항목: 그 줄에 든다" "$rc $out" "test-tree base-verdict: base 에 없는 항목=h3"
  has "F37 base 에 없는 항목: 판정은 브랜치 결함" "$out" "test-tree base-verdict: 판정=브랜치 결함"
  hasnt "F37 base 에 없는 항목: 그 항목으로 base 를 돌리지 않는다" "$(cat "$T/gate.log")" "argv:--sections"
  out=$(bv --base "${sbf%?}" --head "$shf" --expect "$thf" --goals g2)
  check "F37 짧은 sha → 2" "$?" "2"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf")
  check "F37 항목 없음 → 2" "$?" "2"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf" --goals g2 --jobs 0)
  rc=$?
  check "F37 --jobs 0 → 2" "$rc" "2"
  has "F37 --jobs 거부 문면" "$out" "test-tree base-verdict: --jobs 0 는 양의 정수가 아니다"
  out=$(bv --base "$sm" --head "$sx" --expect "$tm" --sections s1)
  check "F37 충돌 → 3" "$?" "3"
  out=$(bv --base 0123456789abcdef0123456789abcdef01234567 --head "$shf" --expect "$thf" --goals g2)
  rc=$?
  check "F37 없는 객체 → 4" "$rc" "4"
  has "F37 없는 객체는 --refmap= fetch 를 이름 댄다" "$out" "git fetch --no-tags --refmap= origin 0123456789abcdef0123456789abcdef01234567"
  : > "$T/gate.log"; : > "$T/make.log"
  out=$(bv --base "$sbf" --head "$shf" --expect "$tm" --goals g2)
  rc=$?
  check "F37 트리 불일치 → 5, 아무것도 돌지 않는다" "$rc|$(cat "$T/gate.log" "$T/make.log")" "5|"
  out=$(bv --base "$sbf" --head "$shf" --expect "$thf" --sections s9)
  check "F37 모르는 항목 → 1" "$?" "1"
  out=$(bv --base "$sa" --head "$sh" --expect "$th" --goals g1)
  rc=$?
  check "F37 base 목록 불가 → 6" "$rc" "6"
  has "F37 base 목록 불가 문면" "$out" "test-tree base-verdict: 판정 없음 — base 트리에서 항목을 나열할 수 없다"

  stamps="$W/.git/cc-cmds-check-push"
  mkdir -p "$stamps"
  printf 'v=2\ncommit=%s\nat=t\nbash=x\n합침=합침\nbase=%s\nbase출처=FETCH_HEAD\nfetch=t\ntested_tree=%s\nsections=s1\ngoals=없음\n절+베이스=없음\n충돌경로=없음\n대역=없음\n' "$sh" "$sm" "$tm" > "$stamps/$th"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s2,s1)
  has "F10 같은 base 와 CI 에만 있는 절" "$out" "test-tree repro: 도장: base=$sm CI base=$sm 같음 · CI 에만 있는 절=s2"
  out=$(repro --base "$sb2" --head "$sh" --expect "$tb2" --sections s1)
  has "F10 다른 base" "$out" "도장: base=$sm CI base=$sb2 다름 · CI 에만 있는 절=없음"
  printf 'commit=%s\nat=t\n' "$sh" > "$stamps/$th"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s2,s1)
  has "F10 v1 도장" "$out" "도장: base=v1 CI base=$sm v1 · CI 에만 있는 절=기록없음"
  rm -f "$stamps/$th"
  out=$(repro --base "$sm" --head "$sh" --expect "$tm" --sections s2,s1)
  has "F10 도장 없음" "$out" "도장: base=도장없음 CI base=$sm 도장없음 · CI 에만 있는 절=도장없음"
  unset CC_TEST_TREE_GATE CC_TEST_TREE_MAKE

  # --- F9 / F24 / F25 ci-base ---------------------------------------------------
  local mg="5959cca9b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6" hd="fce24f1dae7d48ecdf8a406d69b2f735c6da55c0" bs="a2514ee3c2981eeedadc4f5c3cf5f1703110cf4e" tr="94ec407d0a1b2c3d4e5f60718293a4b5c6d7e8f9"
  local G=$'gate-shards (11)\tRun shard 11\t' R=$'rest-tests (1)\tRun rest shard 1\t'
  cib() { (cd "$T/cwd" && CC_TEST_TREE_GH="$T/bin/gh" bash "$self" ci-base --run "${CIB_RUN:-39287256162}" --repo Nharu/cc-cmds "$@" 2>&1); }
  mkdir -p "$T/cwd"

  # F9(i): lines copied verbatim from a real gate shard log — run 39695324829,
  # job 119551256091 「gate-shards (9)」, PR 1385 — with @TAB@ standing for the
  # TAB that separates the three fields. The block is cut after three id lines
  # and closed by the first line that follows the real block.
  local gmg="5c6e3076812d4dad5a2728079105096e6f4580ab" ghd="bbe34da5141e0e17f19a61a8d0e2105b2d6c3e75" gbs="247cfe22693f32a8f27b711722db4a5a11e83e75" gtr="15b61fcbb13c113a56d5c25969df971f29d0a541"
  printf '%s\n' "$gtr" > "$T/gh-tree"
  printf '119551255926\tgate-shards (10)\tsuccess\n119551256091\tgate-shards (9)\tfailure\n' > "$T/gh-jobs"
  while IFS= read -r line; do printf '%s\n' "${line//@TAB@/$'\t'}"; done > "$T/gh-log" <<'EOF'
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:33.8482210Z ##[group]Fetching the repository
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:33.8487894Z [command]/usr/bin/git -c protocol.version=2 fetch --no-tags --prune --no-recurse-submodules --depth=1 origin +5c6e3076812d4dad5a2728079105096e6f4580ab:refs/remotes/pull/1385/merge
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:34.8195282Z  * [new ref]         5c6e3076812d4dad5a2728079105096e6f4580ab -> pull/1385/merge
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:34.8320896Z [command]/usr/bin/git checkout --progress --force refs/remotes/pull/1385/merge
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:35.0079811Z HEAD is now at 5c6e307 Merge bbe34da5141e0e17f19a61a8d0e2105b2d6c3e75 into 247cfe22693f32a8f27b711722db4a5a11e83e75
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:35.6530655Z ##[group]Run make gate-shard SHARD=9 GATE_TABLE="$RUNNER_TEMP/plan/table.tsv" GATE_TIMING_OUT="$RUNNER_TEMP/timing-9.tsv"
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:37.1854713Z test-gate: 좁힌 실행 — 절 31개, 4899줄
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:37.1937406Z test-gate:   id=8 group=base 줄 6099-6202 「# 8. Review-before-merge, and its five staleness grades」
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:37.1994507Z test-gate:   id=9 group=base 줄 6900-6981 「# 9. The un-disableable rules ignore the manifest's rule settings」
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:37.2051679Z test-gate:   id=10 group=base 줄 6982-7013 「# 10. The ledger the gate writes — chained, capped, and its own rows」
gate-shards (9)@TAB@UNKNOWN STEP@TAB@2026-10-21T23:44:41.6189930Z PASS: 구속 다이제스트가 있는 매니페스트가 통과한다
EOF
  : > "$T/gh.log"
  before=$(ls -A "$T/tmp" "$T/cwd")
  out=$(CIB_RUN=39695324829 cib)
  rc=$?
  check "F9(i) 축자 gate 샤드 발췌 → 세 줄 출력과 종료 0, 로그 순서의 id" "$rc
$out" "0
ci-base: run=39695324829 job=119551256091 base=$gbs head=$ghd merge=$gmg tree=$gtr
ci-base: sections=8,9,10 goals=없음
bash scripts/test-tree.sh repro --base $gbs --head $ghd --expect $gtr --sections 8,9,10"
  check "F9(i) 축자 발췌에서 TMPDIR 와 현재 디렉터리에 파일이 생기지 않는다" "$(ls -A "$T/tmp" "$T/cwd")" "$before"
  check "F9(i) 축자 발췌의 tt_ci_parse 를 /bin/bash 로" "$(/bin/bash -c '. "$1"; L=$(cat "$2"); tt_ci_parse L; printf "%s|%s|%s|%s|%s" "$?" "$TT_CI_MERGE" "$TT_CI_BASE" "$TT_CI_SECTIONS" "$TT_CI_GOALS"' _ "$self" "$T/gh-log")" "0|$gmg|$gbs|8,9,10|"

  # F24: the real prefix shape with decoys in every field but the message.
  printf '%s\n' "$tr" > "$T/gh-tree"
  printf '11\tgate-shards (11)\tfailure\n12\tgate-shards (12)\tsuccess\n' > "$T/gh-jobs"
  {
    printf '%s2026-10-19T16:30:00.0000000Z /usr/bin/git -c protocol.version=2 fetch --no-tags --prune --no-recurse-submodules --depth=1 origin +%s:refs/remotes/pull/1360/merge\n' "$G" "$mg"
    printf '%s2026-10-19T16:30:01.0000000Z HEAD is now at 5959cca Merge %s into %s\n' "$G" "$hd" "$bs"
    printf 'gate-shard x\tRun shard 11\t2026-10-19T16:30:02.0000000Z 준비\n'
    printf 'test-gate:   id=zz\tRun shard 11\t2026-10-19T16:30:02.0000000Z 다른 줄\n'
    printf 'gate-shards (11)\trest shard 9/9: decoy\t2026-10-19T16:30:02.0000000Z 미끼\n'
    printf 'gate-shards (11)\tUNKNOWN STEP\t2026-10-19T16:30:02.0000000Z bash scripts/test-gate.sh --sections 0a\n'
    printf '%s2026-10-19T16:30:03.0000000Z test-gate: 좁힌 실행 — 절 3개, 120줄\n' "$G"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate:   id=38-8 group=g 줄 10-40 「t」\n' "$G"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate:   id=0a group=g 줄 50-90 「t」\n' "$G"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate:   id=12b group=g 줄 95-130 「t」\n' "$G"
    printf '%s2026-10-19T16:30:04.0000000Z PASS: something test-gate said\n' "$G"
    printf '%s2026-10-19T16:30:05.0000000Z test-gate: 좁힌 실행 — 절 1개, 9줄\n' "$G"
    printf '%s2026-10-19T16:30:05.0000000Z test-gate:   id=99 group=g 줄 1-9 「t」\n' "$G"
  } > "$T/gh-log"
  : > "$T/gh.log"
  before=$(ls -A "$T/tmp" "$T/cwd")
  out=$(cib)
  rc=$?
  check "F24 미끼가 든 gate 샤드 발췌 → 세 줄 출력과 종료 0, 첫 id 블록만" "$rc
$out" "0
ci-base: run=39287256162 job=11 base=$bs head=$hd merge=$mg tree=$tr
ci-base: sections=38-8,0a,12b goals=없음
bash scripts/test-tree.sh repro --base $bs --head $hd --expect $tr --sections 38-8,0a,12b"
  check "F9(vi) TMPDIR 와 현재 디렉터리에 파일이 생기지 않는다" "$(ls -A "$T/tmp" "$T/cwd")" "$before"
  log=$(TT_X="$(cat "$T/gh-log")"; tt_ci_parse TT_X; printf '%s|%s|%s' "$?" "$TT_CI_SECTIONS" "$TT_CI_GOALS")
  check "F24 /bin/bash 에서도 미끼 줄을 읽지 않는다" "$(/bin/bash -c '. "$1"; L=$(cat "$2"); tt_ci_parse L; printf "%s|%s|%s" "$?" "$TT_CI_SECTIONS" "$TT_CI_GOALS"' _ "$self" "$T/gh-log")" "0|38-8,0a,12b|"
  check "F24 같은 발췌의 tt_ci_parse" "$log" "0|38-8,0a,12b|"

  printf '21\trest-tests (1)\tfailure\n' > "$T/gh-jobs"
  {
    printf '%s2026-10-19T16:30:00.0000000Z /usr/bin/git -c protocol.version=2 fetch --no-tags --prune --no-recurse-submodules --depth=1 origin +%s:refs/remotes/pull/1360/merge\n' "$R" "$mg"
    printf '%s2026-10-19T16:30:01.0000000Z HEAD is now at 5959cca Merge fce24f1dae7d48ecdf8a406d69b2f735c6da55c0 into a2514ee3c2981eeedadc4f5c3cf5f1703110cf4e\n' "$R"
    printf '%s2026-10-19T16:39:58.1000000Z rest-shard: 미측정 목표 33개 (무게 2 으로 적재) — run/scripts/test-a.sh run/scripts/test-b.sh\n' "$R"
    printf '%s2026-10-19T16:39:59.6110449Z rest shard 1/3: run/scripts/test-stage-supervisor.sh run/scripts/test-run-issue-filing.sh\n' "$R"
  } > "$T/gh-log"
  out=$(cib)
  rc=$?
  check "F9(ii)(iii) rest 샤드 발췌 → --goals 만 있는 repro 줄, 바이트까지 같다" "$rc
$out" "0
ci-base: run=39287256162 job=21 base=$bs head=$hd merge=$mg tree=$tr
ci-base: sections=없음 goals=run/scripts/test-stage-supervisor.sh,run/scripts/test-run-issue-filing.sh
bash scripts/test-tree.sh repro --base $bs --head $hd --expect $tr --goals run/scripts/test-stage-supervisor.sh,run/scripts/test-run-issue-filing.sh"

  printf '%s2026-10-19T16:39:59.6110449Z rest shard 1/3: g1\n' "$R" > "$T/gh-log"
  out=$(cib)
  check "F9(iv) 체크아웃 줄 없음 → 1" "$?" "1"
  printf '11\ta\tfailure\n12\tb\tfailure\n' > "$T/gh-jobs"
  out=$(cib)
  rc=$?
  check "F9(v) 실패한 잡 둘 → 2" "$rc" "2"
  has "F9(v) 실패한 잡을 나열한다" "$out" "job=12 「b」"
  printf '11\ta\tsuccess\n' > "$T/gh-jobs"
  out=$(cib)
  check "F9(v) 실패한 잡 0 → 2" "$?" "2"

  printf '11\tgate-shards (11)\tfailure\n' > "$T/gh-jobs"
  {
    printf '%s2026-10-19T16:30:00.0000000Z fetch origin +%s:refs/remotes/pull/1360/merge\n' "$G" "$mg"
    printf '%s2026-10-19T16:30:01.0000000Z HEAD is now at 5959cca Merge %s into %s\n' "$G" "$hd" "$bs"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate: 좁힌 실행 — 절 1개, 9줄\n' "$G"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate:   id=$(touch${IFS}x) group=g 줄 1-9 「t」\n' "$G"
  } > "$T/gh-log"
  before=$(ls -A "$T/tmp" "$T/cwd")
  out=$(cib)
  rc=$?
  check "F9(vii) 형식이 아닌 id → 2" "$rc" "2"
  hasnt "F9(vii) repro 줄을 찍지 않는다" "$out" "bash scripts/test-tree.sh repro"
  check "F9(vii) 파일이 생기지 않는다" "$(ls -A "$T/tmp" "$T/cwd")" "$before"
  {
    printf '%s2026-10-19T16:30:00.0000000Z fetch origin +%s:refs/remotes/pull/1360/merge\n' "$G" "$mg"
    printf '%s2026-10-19T16:30:01.0000000Z HEAD is now at 5959cca Merge %s into %s\n' "$G" "${hd%?}" "$bs"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate: 좁힌 실행 — 절 1개, 9줄\n' "$G"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate:   id=0a group=g 줄 1-9 「t」\n' "$G"
  } > "$T/gh-log"
  out=$(cib)
  rc=$?
  check "F9(vii) 39자 head → 2" "$rc" "2"
  hasnt "F9(vii) 39자 head 에 repro 줄이 없다" "$out" "bash scripts/test-tree.sh repro"

  {
    printf '%s2026-10-19T16:30:00.0000000Z fetch origin +%s:refs/remotes/pull/1360/merge\n' "$G" "$mg"
    printf '%s2026-10-19T16:30:01.0000000Z HEAD is now at 5959cca Merge %s into %s\n' "$G" "$hd" "$bs"
    printf '%s2026-10-19T16:30:03.0000000Z make lint\n' "$G"
  } > "$T/gh-log"
  out=$(cib)
  rc=$?
  check "F25 목록 줄 없음 → 3, 첫 줄과 목록 없음 줄" "$rc
$out" "3
ci-base: run=39287256162 job=11 base=$bs head=$hd merge=$mg tree=$tr
ci-base: 목록 없음 — job=11 「gate-shards (11)」 의 로그에 절 목록도 목표 목록도 없다"
  printf '31\tlint-and-readme\tsuccess\n11\tgate-shards (11)\tfailure\n' > "$T/gh-jobs"
  out=$(cib --job 31)
  rc=$?
  check "F25 --job 이 lint-and-readme 꼴 잡이면 3" "$rc
$out" "3
ci-base: run=39287256162 job=31 base=$bs head=$hd merge=$mg tree=$tr
ci-base: 목록 없음 — job=31 「lint-and-readme」 의 로그에 절 목록도 목표 목록도 없다"
  printf '21\trest-tests (3)\tfailure\n' > "$T/gh-jobs"
  {
    printf '%s2026-10-19T16:30:00.0000000Z fetch origin +%s:refs/remotes/pull/1360/merge\n' "$R" "$mg"
    printf '%s2026-10-19T16:30:01.0000000Z HEAD is now at 5959cca Merge %s into %s\n' "$R" "$hd" "$bs"
    printf '%s2026-10-19T16:30:03.0000000Z rest shard 3/3: 배정된 목표가 없습니다\n' "$R"
  } > "$T/gh-log"
  out=$(cib)
  rc=$?
  check "F25 배정된 목표가 없습니다 → 빈 목록, 두 줄과 목록 없음, 종료 3" "$rc
$out" "3
ci-base: run=39287256162 job=21 base=$bs head=$hd merge=$mg tree=$tr
ci-base: sections=없음 goals=없음
ci-base: 목록 없음 — job=21 「rest-tests (3)」 의 로그에 절 목록도 목표 목록도 없다"
  printf '41\tlint-and-test-macos\tfailure\n' > "$T/gh-jobs"
  {
    printf '%s2026-10-19T16:30:00.0000000Z fetch origin +%s:refs/remotes/pull/1360/merge\n' "$G" "$mg"
    printf '%s2026-10-19T16:30:01.0000000Z HEAD is now at 5959cca Merge %s into %s\n' "$G" "$hd" "$bs"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate: 좁힌 실행 — 절 1개, 9줄\n' "$G"
    printf '%s2026-10-19T16:30:03.0000000Z test-gate:   id=0a group=g 줄 1-9 「t」\n' "$G"
  } > "$T/gh-log"
  out=$(cib)
  rc=$?
  case "$rc|$out" in
    "3|ci-base: 목록 없음 — job=41 「lint-and-test-macos」"*) ok "F25 lint-and-test-macos → 3, 목록 없음 줄만" ;;
    *) bad "F25 lint-and-test-macos → 3, 목록 없음 줄만" "$rc|$out" ;;
  esac
  hasnt "F25 lint-and-test-macos 에 repro 줄이 없다" "$out" "repro"

  # A run still in progress: gh refuses the log of even a finished job with one
  # line and exit 1, so ci-base ends at the log read without a value line.
  printf '11\tgate-shards (11)\tfailure\n' > "$T/gh-jobs"
  printf 'run 39287256162 is still in progress; logs will be available when it is complete\n' > "$T/gh-log-fail"
  out=$(cib)
  rc=$?
  check "F9 진행 중인 런의 로그 거절 → 2" "$rc" "2"
  hasnt "F9 진행 중인 런에 ci-base: run= 줄이 없다" "$out" "ci-base: run="
  hasnt "F9 진행 중인 런에 repro 줄이 없다" "$out" "bash scripts/test-tree.sh repro"
  rm -f "$T/gh-log-fail"

  # --- F38 시험 자리 -----------------------------------------------------------
  # Pools in separate processes share one store. The make double logs when a
  # goal starts and ends, read off the clock at the line it writes; goal rc7
  # ends with 7, goal long waits until TERM reaches it, and goal deaf ignores
  # TERM. Neither ends by itself before this suite's shell is gone, so a pool
  # that waited for them would not end before the shared wait ceiling. Goal long
  # logs `H long` once its TERM trap is in place.
  sed "s|@T@|$T|g" > "$T/bin/slowmake" <<'EOF'
#!/usr/bin/env bash
g="${2:-}"
printf 'S %s %s held=%s\n' "$g" "$(date +%s)" "${CC_TEST_SLOT_HELD-unset}" >> "@T@/slot.log"
case "$g" in
  rc7) exit 7 ;;
  long)
    trap 'printf "T %s\n" "$g" >> "@T@/slot.log"; kill "$sp" 2>/dev/null; exit 143' TERM
    while kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 1; done &
    sp=$!
    printf 'H %s\n' "$g" >> "@T@/slot.log"
    wait "$sp"
    exit 0 ;;
  deaf)
    trap '' TERM
    while kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 1; done &
    printf 'P %s %s\n' "$g" "$!" >> "@T@/slot.log"
    wait
    exit 0 ;;
esac
sleep "${SLOW_SECS:-0}"
printf 'E %s %s\n' "$g" "$(date +%s)" >> "@T@/slot.log"
EOF
  chmod +x "$T/bin/slowmake"
  # One pool of <goals> as process <tag>, two jobs at a time, with the
  # variables given after the goals. Start it with `&`: the background shell
  # becomes the pool's own bash, so a TERM sent to $! reaches the pool. SPFF=1
  # sets TT_FAIL_FAST, SPFD=1 TT_FAIL_DRAIN (the running jobs end and are
  # recorded after a failure) and SPDL=<n> a deadline n seconds after the clone, so a
  # slow clone on a loaded host does not use it up before the first job
  # starts; the goals the deadline cut go to standard error as `sp-cut=`.
  # SPJOBS is the jobs at a time (default 2) and SPLF the TT_LAST_FAILED file.
  # SPNM, when given, is TT_NAMED, and SPPS the progress interval.
  sp() {
    local tag="$1" goals="$2"
    shift 2
    cd "$W" || exit 2
    exec env CC_TEST_TREE_MAKE="$T/bin/slowmake" CC_TEST_TREE_GATE="$T/bin/gate" "$@" bash -c '
      . "$1"; trap "tt_cleanup; exit 143" TERM; TT_FAIL_FAST="${SPFF:-0}" TT_FAIL_DRAIN="${SPFD:-0}" TT_LAST_FAILED="${SPLF:-}"
      [ -z "${SPNM+x}" ] || TT_NAMED="$SPNM"
      TT_PROGRESS_SECS="${SPPS:-60}"
      cd "$2" && tt_clone > /dev/null && TT_JOBS="${SPJOBS:-2}" && { [ -z "${SPDL:-}" ] || TT_DEADLINE=$(( $(date +%s) + SPDL )); } && tt_pool_run "" "$3" > /dev/null; printf "rc=%s\n" "$?"; printf "sp-cut=%s\n" "$TT_CUT_GOALS" >&2; tt_cleanup' _ "$self" "$W" "$goals" > "$T/sp-$tag.out" 2> "$T/sp-$tag.err"
  }
  # Waits until the double logged line $1, or the shared ceiling.
  logwait() {
    wait_until grep -q -- "$1" "$T/slot.log" 2>/dev/null || true
  }
  # The most goals that ran at once, from the S and E lines.
  maxdepth() { awk '$1 == "S" { d++; if (d > m) m = d } $1 == "E" { d-- } END { print m + 0 }' "$T/slot.log"; }
  # The field $2 of the S or E line of goal $1.
  logat() { awk -v k="$1" -v g="$2" '$1 == k && $2 == g { print $3 }' "$T/slot.log"; }

  rm -rf "$T/slots"
  : > "$T/slot.log"
  sp A a1,a2 CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots" SLOW_SECS=3 &
  v=$!
  logwait "^S a1 "
  sp B b1 CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots" SLOW_SECS=3 &
  wait "$v" $!
  after=$(date +%s)
  check "F38 자리 하나면 두 풀의 잡이 겹치지 않는다" "$(maxdepth)|$(cat "$T/sp-A.out" "$T/sp-B.out" | tr '\n' ' ')" "1|rc=0 rc=0 "
  check "F38 먼저 온 풀의 다음 잡이 나중 풀의 잡보다 먼저 돈다" "$(awk '$1 == "S" { printf "%s ", $2 }' "$T/slot.log")" "a1 a2 b1 "
  has "F38 자리를 잡은 잡은 CC_TEST_SLOT_HELD=1 을 받는다" "$(grep '^S b1 ' "$T/slot.log")" "held=1"
  out=$(sed -n 's/^test-tree: 자리 잡음 목표 b1 (\([0-9][0-9]*\)초 대기)$/\1/p' "$T/sp-B.err")
  line=$(sed -n 's/^test-tree: 끝 — 목표 b1 rc=0 \([0-9][0-9]*\)초$/\1/p' "$T/sp-B.err")
  # b1 takes the only slot after a2 has ended, so a time counted from the slot
  # is at most the seconds from a2's end line to the moment both pools were
  # reaped; a time that took the wait in started before a2 did and is longer
  # by the wait than that span, which the 2-second floor makes non-zero.
  v=$(logat E a2)
  if [ -n "$out" ] && [ -n "$line" ] && [ -n "$v" ] && [ "$out" -ge 2 ] && [ $((after - v)) -ge "$line" ]; then
    ok "F38 목표 시간에 자리 대기가 빠진다"
  else
    bad "F38 목표 시간에 자리 대기가 빠진다" "대기=$out 끝=$line a2끝=$v 회수=$after $(cat "$T/sp-B.err")"
  fi

  # The same two pools while every start-time ps of pool B fails, which is what
  # a loaded host does to it: B's reaping must not take the slot or the ticket
  # of the live pool A. The ps double stands on B's PATH alone and fails while
  # $T/ps-fail exists, one log line per failure; a1 runs until $T/a1-go exists,
  # so the order comes from these files and not from time.
  mkdir -p "$T/psfail"
  out=$(command -v ps)
  sed "s|@T@|$T|g; s|@PS@|$out|g" > "$T/psfail/ps" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *lstart=*)
    if [ -e "@T@/ps-fail" ]; then
      printf '%s\n' "$*" >> "@T@/ps-fail.log"
      exit 1
    fi ;;
esac
exec "@PS@" "$@"
EOF
  sed "s|@T@|$T|g" > "$T/bin/flagmake" <<'EOF'
#!/usr/bin/env bash
g="${2:-}"
printf 'S %s %s held=%s\n' "$g" "$(date +%s)" "${CC_TEST_SLOT_HELD-unset}" >> "@T@/slot.log"
if [ "$g" = a1 ]; then
  while [ ! -e "@T@/a1-go" ] && kill -0 "$WAIT_FIXTURE_OWNER" 2>/dev/null; do sleep 0.1; done
fi
printf 'E %s %s\n' "$g" "$(date +%s)" >> "@T@/slot.log"
EOF
  chmod +x "$T/psfail/ps" "$T/bin/flagmake"
  tickets() { [ "$(find "$T/slots/queue" -name '[0-9]*' 2>/dev/null | wc -l | tr -d ' ')" = "$1" ]; }
  # Two failed whole-host reads mean one reaping ran from start to end under
  # the failure.
  psfails() { grep -c -- '^-A ' "$T/ps-fail.log"; }
  reaped() { [ "$(psfails)" -ge 2 ] || grep -q '^S b1 ' "$T/slot.log"; }
  rm -rf "$T/slots" "$T/ps-fail" "$T/a1-go"
  : > "$T/slot.log"
  : > "$T/ps-fail.log"
  sp A a1,a2 CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots" CC_TEST_TREE_MAKE="$T/bin/flagmake" &
  v=$!
  logwait "^S a1 "
  wait_until tickets 1
  sp B b1 CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots" CC_TEST_TREE_MAKE="$T/bin/flagmake" PATH="$T/psfail:$PATH" &
  after=$!
  wait_until tickets 2
  : > "$T/ps-fail"
  wait_until reaped
  out=$(psfails)
  line=$(grep -c '^S b1 ' "$T/slot.log")
  if [ "$line" = 0 ] && [ "$out" -ge 2 ]; then
    ok "F38 ps 가 실패해도 b1 은 a1 이 자리를 쥔 동안 시작하지 않는다"
  else
    bad "F38 ps 가 실패해도 b1 은 a1 이 자리를 쥔 동안 시작하지 않는다" "S b1=$line ps 실패=$out $(cat "$T/sp-B.err")"
  fi
  : > "$T/a1-go"
  wait "$v" "$after"
  check "F38 ps 가 실패해도 먼저 온 풀의 잡이 모두 먼저 돈다" "$(awk '$1 == "S" { printf "%s ", $2 }' "$T/slot.log")" "a1 a2 b1 "
  check "F38 ps 가 실패해도 두 풀의 잡이 겹치지 않는다" "$(maxdepth)|$(cat "$T/sp-A.out" "$T/sp-B.out" | tr '\n' ' ')" "1|rc=0 rc=0 "
  rm -rf "$T/psfail" "$T/ps-fail" "$T/ps-fail.log" "$T/a1-go"

  # --- F52 부하 샘플 -------------------------------------------------------------
  # A pool with a load record: it samples as it starts, says 자리부족 while
  # another pool holds the only slot and it runs nothing, and writes the failed
  # goal with the time its job started.
  #
  # The make double of the recording pools. Its goal names the pool's load
  # record, $T/<goal>, because TT_LOAD_LOG is unset inside a job. It logs
  # `S <goal> <epoch>` and fails with 7 once the record holds a sample taken
  # after the last 자리부족 one, so that sample always lies between the job's
  # start and its end. Goal load52-joblate logs its S line after that sample too.
  sed "s|@T@|$T|g; s|@S@|$(dirname "$self")|g" > "$T/bin/loadmake" <<'EOF'
#!/usr/bin/env bash
g="${2:-}"
. "@S@/wait-fixture.sh"
sampled() { awk -F '\t' '$1 == "샘플" { if ($6 == "자리부족") { w = 1; f = 0 } else if (w) f = 1 } END { exit !f }' "@T@/$g"; }
[ "$g" != load52-joblate ] || wait_until sampled
printf 'S %s %s\n' "$g" "$(date +%s)" >> "@T@/slot.log"
wait_until sampled
exit 7
EOF
  chmod +x "$T/bin/loadmake"
  # Each failure line of load record $1 as `<attempt> <item> <verdict> <permille>
  # <state> <phase>`. The verdict places the start time between two times the
  # same pool read: the last 자리부족 sample (equal passes) and the first sample
  # after it (equal does not, a `sleep 1` lies between). The job's own clock
  # reading is no bound, since the two processes read theirs in either order.
  start52() {
    awk -F '\t' '
      $1 == "샘플" && $6 == "자리부족" { lo = $3; hi = ""; next }
      $1 == "샘플" && lo != "" && hi == "" { hi = $3 }
      $1 == "실패" {
        if ($5 !~ /^[0-9]+$/) v = "숫자아님"
        else if (lo == "" || hi == "") v = "경계없음"
        else if ($5 + 0 < lo + 0) v = "이르다"
        else if ($5 + 0 >= hi + 0) v = "늦다"
        else v = "안"
        print $2, $4, v, $6, $7, $8
      }' "$1"
  }
  # How the S time of goal $1 stands to the start time in its record.
  skew52() {
    local s t
    s=$(logat S "$1")
    t=$(awk -F '\t' '$1 == "실패" { print $5 }' "$T/$1")
    if [ -z "$s" ] || [ -z "$t" ]; then printf 'S 나 t0 없음'
    elif [ "$s" -gt "$t" ]; then printf 'S > t0'
    elif [ "$s" -lt "$t" ]; then printf 'S < t0'
    else printf 'S = t0'; fi
  }
  # `check` for load record $2, which a failure shows whole.
  check52() {
    if [ "$3" = "$4" ]; then ok "$1"; else bad "$1" "got「$3」 want「$4」 기록: $(cat "$2")"; fi
  }
  rm -rf "$T/slots" "$T/load52"
  : > "$T/slot.log"
  sp A a1 CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots" SLOW_SECS=5 &
  v=$!
  logwait "^S a1 "
  sp B load52 CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots" CC_TEST_TREE_MAKE="$T/bin/loadmake" SPPS=1 TT_LOAD_LOG="$T/load52" TT_LOAD_ATTEMPT=7-7 CC_CHECK_PUSH_LOAD_SAMPLE="4 8" &
  wait "$v" $!
  check "F52 풀은 시작할 때와 자리를 기다리는 동안 잰다" "$(awk -F '\t' '$1 == "샘플" { print $2, $4, $5, $6, $7 }' "$T/load52" | uniq | sed -n '1,2p')" "7-7 진행 500 비포화 본실행
7-7 진행 500 자리부족 본실행"
  check52 "F52 실패 줄은 항목과 잡의 시작 시각을 싣는다" "$T/load52" "$(start52 "$T/load52")" "7-7 load52 안 500 비포화 본실행"

  # The same verdict while the two clocks are read apart in either direction,
  # and with a wrong start time. Each pool sources a file that redefines one
  # function of this script with one place changed by sed; a sed that no longer
  # matches leaves the function as it is, and that pool's check fails.
  mut52() {  # <name> <function> <sed program>
    printf '. "%s"\n. "%s/wait-fixture.sh"\neval "$(declare -f %s | sed '\''%s'\'')"\n' "$self" "$(dirname "$self")" "$2" "$3" > "$T/pool52-$1"
  }
  mut52 joblate tt_pool_start ''
  mut52 poollate tt_pool_start "s#TT_PJ_T0\[\$i\]=#wait_until grep -q \"^S load52-poollate \" \"$T/slot.log\"; sleep 1; &#"
  mut52 start tt_pool_start 's#TT_PJ_T0\[$i\]=$(date +%s)#TT_PJ_T0[$i]=$t0#'
  mut52 finish tt_pool_finish 's#TT_PJ_DONE\[$i\]=1#&; TT_PJ_T0[$i]=$(date +%s)#'
  mut52 empty tt_pool_start 's#TT_PJ_T0\[$i\]=$(date +%s)#TT_PJ_T0[$i]=#'
  mut52 word tt_pool_start 's#TT_PJ_T0\[$i\]=$(date +%s)#TT_PJ_T0[$i]=x#'
  waited52() { grep -q '자리부족' "$T/load52-$1" 2>/dev/null; }
  # This shell holds the only slot of each pool until that pool has recorded
  # its wait.
  v=""
  for out in joblate poollate start finish empty word; do
    mkdir -p "$T/slots-$out/slot-1"
    printf 'pool %s %s\n' "$$" "$(ts_fp "$$")" > "$T/slots-$out/slot-1/owner"
    ( self="$T/pool52-$out"
      sp "$out" "load52-$out" CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots-$out" CC_TEST_TREE_MAKE="$T/bin/loadmake" SPPS=1 TT_LOAD_LOG="$T/load52-$out" TT_LOAD_ATTEMPT=7-7 CC_CHECK_PUSH_LOAD_SAMPLE="4 8" ) &
    v="$v $!"
  done
  for out in joblate poollate start finish empty word; do
    wait_until waited52 "$out"
    rm -rf "$T/slots-$out/slot-1"
  done
  wait $v
  check52 "F52 잡이 시각을 더 늦게 읽어도 시작 시각은 두 샘플 사이다" "$T/load52-joblate" "$(start52 "$T/load52-joblate")|$(skew52 load52-joblate)" "7-7 load52-joblate 안 500 비포화 본실행|S > t0"
  check52 "F52 풀이 시각을 더 늦게 읽어도 시작 시각은 두 샘플 사이다" "$T/load52-poollate" "$(start52 "$T/load52-poollate")|$(skew52 load52-poollate)" "7-7 load52-poollate 안 500 비포화 본실행|S < t0"
  check52 "F52 풀이 시작한 시각을 적으면 이르다" "$T/load52-start" "$(start52 "$T/load52-start")" "7-7 load52-start 이르다 500 비포화 본실행"
  check52 "F52 잡이 끝난 뒤의 시각을 적으면 늦다" "$T/load52-finish" "$(start52 "$T/load52-finish")" "7-7 load52-finish 늦다 500 비포화 본실행"
  check52 "F52 시작 시각이 비면 숫자가 아니다" "$T/load52-empty" "$(start52 "$T/load52-empty")" "7-7 load52-empty 숫자아님 500 비포화 본실행"
  check52 "F52 시작 시각이 낱말이면 숫자가 아니다" "$T/load52-word" "$(start52 "$T/load52-word")" "7-7 load52-word 숫자아님 500 비포화 본실행"
  rm -rf "$T/bin/loadmake" "$T/pool52-"* "$T/load52-"* "$T/slots-"*

  ls52() {  # <load double> <threshold> <tt_load_sample arguments…> → state, what was written
    local d="$1" t="$2"
    shift 2
    rm -f "$T/load52"
    (
      TT_LOAD_LOG="$T/load52" TT_LOAD_ATTEMPT=1-1 TT_LOAD_PHASE="" CC_CHECK_PUSH_LOAD_SAMPLE="$d" CHECK_PUSH_SATURATION_PERMILLE="$t"
      tt_load_sample "$@"
      printf '%s|' "$TT_LOAD_STATE"
    )
    cut -f 5- "$T/load52" | tr '\t\n' ' ;'
  }
  check "F52 문턱에 닿으면 포화" "$(ls52 "12 8" 1500 시작)" "포화|1500 포화 본실행;"
  check "F52 문턱 아래는 비포화" "$(ls52 "11.99 8" "" 시작)" "비포화|1498 비포화 본실행;"
  check "F52 숫자가 아닌 문턱은 1500" "$(ls52 "12 8" x 시작)" "포화|1500 포화 본실행;"
  check "F52 포화면 자리를 기다려도 포화" "$(ls52 "12 8" 1500 진행 1)" "포화|1500 포화 본실행;"
  check "F52 읽지 못한 부하는 미상" "$(ls52 "x 8" 1500 진행 1)" "미상|- 미상 본실행;"
  check "F52 실패는 항목마다 한 줄" "$(ls52 "12 8" 1500 실패 a,b 5)" "포화|5 1500 포화 본실행;5 1500 포화 본실행;"
  check "F52 시도 id 가 없으면 적지 않는다" "$(rm -f "$T/load52"; TT_LOAD_LOG="$T/load52" tt_load_sample 시작; [ -e "$T/load52" ] && echo 있음 || echo 없음)" "없음"

  rm -rf "$T/slots"
  mkdir -p "$T/slots/weights"
  printf '2\n' > "$T/slots/weights/make:w1"
  printf '2\n' > "$T/slots/weights/make:w2"
  : > "$T/slot.log"
  sp A w1 CC_TEST_SLOTS=3 CC_TEST_SLOTS_DIR="$T/slots" SLOW_SECS=2 &
  v=$!
  sp B w2 CC_TEST_SLOTS=3 CC_TEST_SLOTS_DIR="$T/slots" SLOW_SECS=2 &
  wait "$v" $!
  check "F38 무게 2 의 잡 둘은 자리 셋에서 겹치지 않는다" "$(maxdepth)|$(grep -c '^S ' "$T/slot.log")" "1|2"

  rm -rf "$T/slots"
  : > "$T/slot.log"
  sp A rc7 CC_TEST_SLOTS=2 CC_TEST_SLOTS_DIR="$T/slots" &
  wait $!
  has "F38 잡 셸은 대역 목표의 종료 코드를 돌려준다" "$(cat "$T/sp-A.err")" "test-tree: 끝 — 목표 rc7 rc=7 "
  check "F38 종료 코드 7 의 목표는 풀을 실패시킨다" "$(cat "$T/sp-A.out")" "rc=1"

  rm -rf "$T/slots"
  : > "$T/slot.log"
  sp A long CC_TEST_SLOTS=2 CC_TEST_SLOTS_DIR="$T/slots" &
  v=$!
  logwait "^H long$"
  kill -TERM "$v" 2>/dev/null
  wait "$v"
  check "F38 정리 때의 TERM 이 잡 셸을 지나 대역 목표까지 닿는다" "$(grep -c '^T long$' "$T/slot.log")" "1"
  check "F38 정리가 자기 자리와 표를 지운다" "$(find "$T/slots" -name 'slot-*' | wc -l | tr -d ' ')|$(find "$T/slots/queue" -name '[0-9]*' | wc -l | tr -d ' ')" "0|0"

  : > "$T/slot.log"
  rm -rf "$T/slots"
  sp A o1 CC_TEST_SLOTS=0 CC_TEST_SLOTS_DIR="$T/slots" &
  wait $!
  check "F38 CC_TEST_SLOTS=0 이면 저장소도 CC_TEST_SLOT_HELD 도 없다" "$([ -e "$T/slots" ] && echo 있음 || echo 없음)|$(cat "$T/sp-A.out")|$(grep '^S o1 ' "$T/slot.log" | cut -d' ' -f4)" "없음|rc=0|held=unset"
  : > "$T/slot.log"
  sp A d1 CC_TEST_SLOTS_DIR="$T/slots" &
  wait $!
  check "F38 CC_TEST_SLOTS 가 없는 기본 실행은 저장소도 CC_TEST_SLOT_HELD 도 없다" "$([ -e "$T/slots" ] && echo 있음 || echo 없음)|$(cat "$T/sp-A.out")|$(grep '^S d1 ' "$T/slot.log" | cut -d' ' -f4)" "없음|rc=0|held=unset"
  hasnt "F38 기본 실행은 자리 줄을 남기지 않는다" "$(cat "$T/sp-A.err")" "자리"
  : > "$T/slot.log"
  sp A rc7 CC_TEST_SLOTS_DIR="$T/slots" &
  wait $!
  has "F38 기본 실행도 대역 목표의 종료 코드를 그대로 받는다" "$(cat "$T/sp-A.err")" "test-tree: 끝 — 목표 rc7 rc=7 "
  check "F38 기본 실행도 종료 코드 7 의 목표로 풀을 실패시키고 저장소를 만들지 않는다" "$(cat "$T/sp-A.out")|$([ -e "$T/slots" ] && echo 있음 || echo 없음)" "rc=1|없음"
  : > "$T/slot.log"
  sp A o2 CC_TEST_SLOT_HELD=1 CC_TEST_SLOTS_DIR="$T/slots" &
  wait $!
  check "F38 자리 안에서 뜬 풀은 자리를 잡지 않는다" "$([ -e "$T/slots" ] && echo 있음 || echo 없음)|$(cat "$T/sp-A.out")" "없음|rc=0"
  # An unattended run with CC_TEST_SLOTS unset follows the default constant of
  # scripts/test-slots.sh, so the expected outcome is derived from it.
  v=$(CC_PIPELINE_RUN_ID=f38 && unset CC_TEST_SLOTS && ts_set_count 2>/dev/null && printf '%s' "$TS_N")
  if [ "${v:-0}" -gt 0 ]; then v="있음|rc=0|held=1"; else v="없음|rc=0|held=unset"; fi
  : > "$T/slot.log"
  rm -rf "$T/slots"
  sp A u1 CC_PIPELINE_RUN_ID=f38 CC_TEST_SLOTS_DIR="$T/slots" &
  wait $!
  check "F38 CC_TEST_SLOTS 가 없는 무인 기본 실행은 무인 기본값을 따른다" "$([ -e "$T/slots" ] && echo 있음 || echo 없음)|$(cat "$T/sp-A.out")|$(grep '^S u1 ' "$T/slot.log" | cut -d' ' -f4)" "$v"
  # A job started without a slot at the wait cap passes CC_TEST_SLOT_HELD=1 on
  # too: the only slot is held by a live process that is not the pool.
  : > "$T/slot.log"
  rm -rf "$T/slots"
  mkdir -p "$T/slots/slot-1"
  printf 'pool %s %s\n' "$$" "$(ts_fp "$$")" > "$T/slots/slot-1/owner"
  sp A f1 CC_TEST_SLOTS=1 CC_TEST_SLOTS_DIR="$T/slots" CC_TEST_SLOTS_WAIT_MAX=0 &
  wait $!
  check "F38 상한에 닿아 자리 없이 띄운 잡도 CC_TEST_SLOT_HELD=1 을 받는다" "$(cat "$T/sp-A.out")|$(grep '^S f1 ' "$T/slot.log" | cut -d' ' -f4)" "rc=0|held=1"
  has "F38 자리 없이 띄운 잡은 상한 경고를 남긴다" "$(cat "$T/sp-A.err")" "상한 0초에 닿았다, 자리 없이 띄운다"
  rm -rf "$T/slots"

  check "F38 무게 계산: CPU 25초 / 벽시계 10초 → 올림(2.25) = 3" "$(ts_weight_calc "0m20.000s 0m5.000s" 10)" "3"
  check "F38 무게 계산: CPU/벽시계 2.25 경계 → 2" "$(ts_weight_calc "0m22.500s 0m0.000s" 10)" "2"
  check "F38 무게 계산: 벽시계 10초 미만이면 갱신하지 않는다" "$(ts_weight_calc "0m50.000s 0m0.000s" 9)" ""

  # --- F41 풀의 멈춤 조건과 실패의 즉시 보고 ------------------------------------
  # With TT_FAIL_FAST 1 alone the first failure stops the pool: the other job
  # is stopped and named unfinished, and the status is the failure's. With
  # TT_FAIL_DRAIN 1 as well the running job ends and is recorded, and only the
  # job never started is unfinished; a deadline met while draining stops it.
  : > "$T/slot.log"
  sp A rc7,long CC_TEST_SLOTS=0 SPFF=1 &
  v=$!
  if wait_pid_gone "$v"; then v=예; else kill -TERM "$v" 2>/dev/null; wait "$v" 2>/dev/null; v=아니오; fi
  check "F41 조기 종료: 실패가 이기고 도는 잡은 끊긴다" "$(cat "$T/sp-A.out")|$(grep -c '^T long$' "$T/slot.log")" "rc=1|1"
  has "F41 조기 종료: 실패 확정 줄" "$(cat "$T/sp-A.err")" "test-tree: 실패 확정 — 목표 rc7 rc=7"
  has "F41 조기 종료: 멈춘 까닭" "$(cat "$T/sp-A.err")" "test-tree: 멈춤 — 실패 확정 · 새 잡을 시작하지 않고 도는 잡 1개를 끊는다"
  has "F41 조기 종료: 끝나지 않은 항목 줄" "$(cat "$T/sp-A.err")" "test-tree: 끝나지 않은 항목 — long"
  check "F41 조기 종료: 실패에 끊긴 목표는 시간 예산에 잘린 목표가 아니다" "$(sed -n 's/^sp-cut=//p' "$T/sp-A.err")" ""
  check "F41 조기 종료는 긴 잡을 기다리지 않는다: 풀이 공용 상한 안에 끝난다" "$v" "예"
  # Draining: rc7 fails at once, w9 sleeps and ends by itself, and w8 waits
  # behind the two jobs at a time and never starts.
  : > "$T/slot.log"
  sp A rc7,w9,w8 CC_TEST_SLOTS=0 SPFF=1 SPFD=1 SLOW_SECS=3 &
  wait $!
  check "F41 드레인: 실패가 이기고 도는 잡은 끊기지 않고 끝 줄을 남긴다" "$(cat "$T/sp-A.out")|$(grep -c '^E w9 ' "$T/slot.log")|$(grep -c '^T ' "$T/slot.log")" "rc=1|1|0"
  has "F41 드레인: 끝난 잡의 끝 줄" "$(cat "$T/sp-A.err")" "test-tree: 끝 — 목표 w9 rc=0"
  check "F41 드레인: 멈춤 줄은 들어갈 때 한 번, 도는 잡 수와 함께" \
    "$(grep -c '^test-tree: 멈춤 — 실패 확정 · 새 잡을 시작하지 않고 도는 잡 1개는 끝까지 돌려 기록한다$' "$T/sp-A.err")|$(grep -c '^test-tree: 멈춤' "$T/sp-A.err")" "1|1"
  check "F41 드레인: 시작하지 않은 잡만 끝나지 않은 항목이고 시작되지 않았다" \
    "$(grep '끝나지 않은 항목' "$T/sp-A.err")|$(grep -c '^S w8 ' "$T/slot.log")" "test-tree: 끝나지 않은 항목 — w8|0"
  check "F41 드레인: 시간 예산에 잘린 목표가 없다" "$(sed -n 's/^sp-cut=//p' "$T/sp-A.err")" ""
  # A deadline met while draining stops the running job as a deadline does,
  # says its own stop line once more, and names the job cut; the failure still
  # decides the status.
  : > "$T/slot.log"
  sp A rc7,deaf CC_TEST_SLOTS=0 SPFF=1 SPFD=1 SPDL=4 CC_CHECK_PUSH_STOP_GRACE=1 &
  v=$!
  if wait_pid_gone "$v"; then v=예; else kill -TERM "$v" 2>/dev/null; wait "$v" 2>/dev/null; v=아니오; fi
  check "F41 드레인 중 마감: 실패가 이기고 상한 안에 끝난다" "$(cat "$T/sp-A.out")|$v" "rc=1|예"
  check "F41 드레인 중 마감: 드레인 멈춤 줄 한 번과 마감 멈춤 줄 한 번" \
    "$(grep -c '^test-tree: 멈춤 — 실패 확정 · 새 잡을 시작하지 않고 도는 잡 1개는 끝까지 돌려 기록한다$' "$T/sp-A.err")|$(grep -c '^test-tree: 멈춤 — 시간 예산 마감 · ' "$T/sp-A.err")" "1|1"
  has "F41 드레인 중 마감: 끊긴 잡의 줄" "$(cat "$T/sp-A.err")" "test-tree: 끊음 — 목표 deaf rc="
  has "F41 드레인 중 마감: 끝나지 않은 항목 줄" "$(cat "$T/sp-A.err")" "test-tree: 끝나지 않은 항목 — deaf"
  has "F41 드레인 중 마감: 잘린 목표를 돌려준다" "$(cat "$T/sp-A.err")" "sp-cut=deaf"
  e=$(awk '$1 == "P" && $2 == "deaf" { print $3 }' "$T/slot.log")
  [ -z "$e" ] || kill -KILL "$e" 2>/dev/null
  # Without it every job runs to its end, and the failure is said when it is
  # reaped, before the slower job ends, and not again after the pool.
  : > "$T/slot.log"
  sp A rc7,w9 CC_TEST_SLOTS=0 SLOW_SECS=3 &
  wait $!
  check "F41 대화형: 모든 잡이 끝까지 돈다" "$(cat "$T/sp-A.out")|$(grep -c '^E w9 ' "$T/slot.log")" "rc=1|1"
  v=$(awk '/실패 확정 — 목표 rc7/ { f = NR } /끝 — 목표 w9 / { e = NR } END { print (f && e && f < e) ? "앞" : "뒤" }' "$T/sp-A.err")
  check "F41 대화형: 실패 확정 줄이 느린 잡의 끝보다 먼저 나온다" "$v" "앞"
  hasnt "F41 대화형: 끝나지 않은 항목이 없다" "$(cat "$T/sp-A.err")" "끝나지 않은 항목"
  check "F41 실패한 잡의 출력 머리는 한 번만 나온다" "$(grep -c '^=== test-tree: 잡 목표 rc7 ===$' "$T/sp-A.err")" "1"
  # A job that ignores TERM is killed after the grace, and the deadline makes
  # the pool unfinished, not failed: status 5 and the goal named as cut.
  : > "$T/slot.log"
  sp A deaf CC_TEST_SLOTS=0 SPDL=4 CC_CHECK_PUSH_STOP_GRACE=1 &
  v=$!
  if wait_pid_gone "$v"; then v=예; else kill -TERM "$v" 2>/dev/null; wait "$v" 2>/dev/null; v=아니오; fi
  check "F41 마감: 미완은 종료 코드 5" "$(cat "$T/sp-A.out")" "rc=5"
  has "F41 마감: 멈춘 까닭" "$(cat "$T/sp-A.err")" "test-tree: 멈춤 — 시간 예산 마감"
  has "F41 마감: 끊긴 잡의 줄" "$(cat "$T/sp-A.err")" "test-tree: 끊음 — 목표 deaf rc="
  has "F41 마감: 끝나지 않은 항목 줄" "$(cat "$T/sp-A.err")" "test-tree: 끝나지 않은 항목 — deaf"
  has "F41 마감: 잘린 목표를 돌려준다" "$(cat "$T/sp-A.err")" "sp-cut=deaf"
  hasnt "F41 마감: 실패 확정이 아니다" "$(cat "$T/sp-A.err")" "실패 확정"
  e=$(awk '$1 == "P" && $2 == "deaf" { print $3 }' "$T/slot.log")
  if [ -n "$e" ] && ! kill -0 "$e" 2>/dev/null && [ "$v" = 예 ]; then
    ok "F41 TERM 을 무시하는 잡은 유예 뒤 KILL 로 내려간다"
  else
    [ -z "$e" ] || kill -KILL "$e" 2>/dev/null
    bad "F41 TERM 을 무시하는 잡은 유예 뒤 KILL 로 내려간다" "pid=$e 상한안종료=$v"
  fi

  # --- F49 지명한 목표가 있는 풀 ---------------------------------------------------
  # The asked-for goals start first whatever the order given, the failure of
  # one keeps only the derived goals from starting, and the pool ends once the
  # asked-for ones have.
  : > "$T/slot.log"
  sp A d1,rc7,n1,n2 CC_TEST_SLOTS=0 SPFF=1 SPFD=1 SPJOBS=1 SPNM=rc7,n1,n2 &
  wait $!
  check "F49 지명 목표가 먼저 시작하고, 실패 뒤에도 남은 지명 목표가 시작한다" \
    "$(cat "$T/sp-A.out")|$(awk '$1 == "S" { printf "%s ", $2 }' "$T/slot.log")" "rc=1|rc7 n1 n2 "
  has "F49 멈춤 줄은 유도 목표의 새 잡만 막는다고 말한다" "$(cat "$T/sp-A.err")" "test-tree: 멈춤 — 실패 확정 · 유도 목표의 새 잡을 시작하지 않고 도는 잡 0개는 끝까지 돌려 기록한다"
  has "F49 시작하지 않은 유도 목표만 끝나지 않은 항목이다" "$(cat "$T/sp-A.err")" "test-tree: 끝나지 않은 항목 — d1"
  # A derived goal's failure does the same, and an empty list asks for none.
  : > "$T/slot.log"
  sp A rc7,d1 CC_TEST_SLOTS=0 SPFF=1 SPFD=1 SPJOBS=1 SPNM= &
  wait $!
  check "F49 지명 목표가 없으면 실패 뒤 아무 목표도 시작하지 않는다" \
    "$(cat "$T/sp-A.out")|$(awk '$1 == "S" { printf "%s ", $2 }' "$T/slot.log")|$(grep '끝나지 않은 항목' "$T/sp-A.err")" "rc=1|rc7 |test-tree: 끝나지 않은 항목 — d1"
  # A deadline still keeps an asked-for goal from starting.
  : > "$T/slot.log"
  sp A long,n1 CC_TEST_SLOTS=0 SPFF=1 SPFD=1 SPJOBS=1 SPNM=long,n1 SPDL=4 CC_CHECK_PUSH_STOP_GRACE=1 &
  v=$!
  if wait_pid_gone "$v"; then v=예; else kill -TERM "$v" 2>/dev/null; wait "$v" 2>/dev/null; v=아니오; fi
  check "F49 마감은 지명 목표도 끊는다" "$(cat "$T/sp-A.out")|$v|$(grep -c '^S n1 ' "$T/slot.log")" "rc=5|예|0"

  # --- F50 base-verdict --unrelated ------------------------------------------------
  # The comparison itself, on files.
  printf 'PASS: a\n  FAIL: 하나 — got 12\nx FAIL /v/T//cc-test-tree.Ab12Cd/tree/a.sh:10\n' > "$T/fa"
  printf 'FAIL: 셋\nx FAIL /w/cc-test-tree.zzzzzz/items/7/a.sh:99\n  FAIL: 하나 — got 3\n' > "$T/fb"
  v=$(tt_same_failure "$T/fa" "$T/fb" "$T/fc" && echo 같음)
  check "F50 경로·숫자·자세한 값만 다른 실패 줄은 같다" "$v" "같음"
  v=$(tt_same_failure "$T/fb" "$T/fa" "$T/fc" || echo 다름)
  check "F50 시험 트리에만 있는 실패 줄은 같지 않다" "$v" "다름"
  printf 'FAIL: 하나\nFAIL: 하나\n' > "$T/fa"
  printf 'FAIL: 하나\n' > "$T/fb"
  v=$(tt_same_failure "$T/fa" "$T/fb" "$T/fc" || echo 다름)
  check "F50 같은 줄이 더 많이 나오면 같지 않다" "$v" "다름"
  printf 'lint: 나쁨 3\nFAILED\n' > "$T/fa"
  printf 'FAILED\nlint: 나쁨 4\n' > "$T/fb"
  v=$(tt_same_failure "$T/fa" "$T/fb" "$T/fc" && echo 같음)
  check "F50 FAIL 낱말이 없으면 출력 전체를 비교한다" "$v" "같음"
  printf 'FAIL: 하나\n' > "$T/fb"
  v=$(tt_same_failure "$T/fa" "$T/fb" "$T/fc" || echo 다름)
  check "F50 한쪽에만 FAIL 낱말이 있어도 출력 전체를 비교한다" "$v" "다름"
  # The ends of two runs. In a 다름 case the tested tree's failure lines are all
  # in the base's, and yet the failure is not shown to be the base's.
  f50_end() {  # <label> <want> <tested tree's output> <base's output>
    printf "$3" > "$T/fa"
    printf "$4" > "$T/fb"
    check "F50 $1" "$(tt_same_failure "$T/fa" "$T/fb" "$T/fc" && echo 같음 || echo 다름)" "$2"
  }
  f50_end "두 출력이 모두 비면 같은 실패가 아니다" 다름 '' ''
  f50_end "시험 트리의 출력만 비어도 같은 실패가 아니다" 다름 '\n' 'lint: 나쁨 3\n'
  f50_end "make 의 줄만 있으면 같은 실패가 아니다" 다름 'make: *** [x] Error 1\n' 'make: *** [x] Error 1\n'
  f50_end "FAIL 줄 없이 도중에 멈춘 출력은 같은 실패가 아니다" 다름 '검사 1\n검사 2\n' '검사 1\n검사 2\n나쁨 3\n'
  f50_end "되풀이되는 줄에서 멈춘 출력은 같은 실패가 아니다" 다름 'ok 1\n' 'ok 1\nbad\nok 2\n'
  f50_end "FAIL 줄 뒤에 조용히 멈추면 같은 실패가 아니다" 다름 'FAIL: a\nok 2\n' 'FAIL: a\nok 2\n3 passed, 1 failed\n'
  f50_end "FAIL 줄 뒤에 다른 오류로 죽으면 같은 실패가 아니다" 다름 'FAIL: a\na.sh: line 3: x: unbound variable\n' 'FAIL: a\n3 passed, 1 failed\n'
  f50_end "make 의 오류 번호가 다르면 같은 실패가 아니다" 다름 'FAIL: a\nmake: *** [Makefile:3: x] Error 137\n' 'FAIL: a\nmake: *** [Makefile:3: x] Error 1\n'
  f50_end "make 의 오류 번호까지 같으면 같은 실패다" 같음 'FAIL: a\n4 passed, 1 failed\nmake[1]: *** [Makefile:9: x] Error 1\n' 'FAIL: b\nFAIL: a\n3 passed, 2 failed\nmake[1]: *** [Makefile:3: x] Error 1\n'
  f50_end "끝 줄이 mktemp 가 지은 이름만 다르면 같은 실패다" 같음 'FAIL: a\n캡처 /v/cc-test-tree.Ab12Cd/pool/job-1/tmp/d.abcdef/o.Zx9kLm (보기)\n' 'FAIL: a\n캡처 /w/cc-test-tree.zzzzzz/pool/job-0/tmp/d.123456/o.aB3dEf (보기)\n'
  f50_end "끝 줄의 경로가 다르면 같은 실패가 아니다" 다름 'FAIL: a\n캡처 /v/cc-test-tree.Ab12Cd/pool/job-1/tmp/x.Zx9kLm\n' 'FAIL: a\n캡처 /w/cc-test-tree.zzzzzz/pool/job-0/tmp/o.aB3dEf\n'
  f50_end "끝 줄이 틀 없는 mktemp 의 이름만 다르면 같은 실패다" 같음 'FAIL: a\n남김 /v/cc-test-tree.Ab12Cd/pool/job-1/tmp/tmp.Zx9kLmQw3R\n' 'FAIL: a\n남김 /w/cc-test-tree.zzzzzz/pool/job-0/tmp/tmp.aB3dEf7hJk\n'
  f50_end "베이스의 마지막 FAIL 줄 앞에서 멈추면 같은 실패가 아니다" 다름 'FAIL: a\n' 'FAIL: a\nFAIL: b\n'
  f50_end "되풀이되는 FAIL 줄의 일부에서 멈추면 같은 실패가 아니다" 다름 'FAIL: a — 1.sh\n' 'FAIL: a — 1.sh\nFAIL: a — 2.sh\n'
  f50_end "끝의 FAIL 줄이 같은 수로 있으면 같은 실패다" 같음 'FAIL: b\nFAIL: a\n' 'FAIL: a\nFAIL: b\n'
  # A `run/...` goal's output as make prints it: the recipe, what the suite said
  # ($3 here, $4 on the base), the wrapper's closing line and make's error.
  f50_run() {  # <label> <want> <tested tree's lines> <base's lines>
    local top='bash scripts/test-slots.sh --run make:run/a.sh x -- bash scripts/suite-guard.sh a.sh\nsuite-guard[a.sh]: MAKEFLAGS 에 jobserver 없음\n'
    local end='make: *** [run/a.sh] Error 1\n'
    f50_end "run 목표: $1" "$2" "$top$3suite-guard[a.sh]: 종료 rc=1 소요 2s\n$end" "$top$4suite-guard[a.sh]: 종료 rc=1 소요 31s\n$end"
  }
  f50_run "끝까지 돈 두 실행은 같은 실패다" 같음 'FAIL: a\n4 passed, 1 failed\n' 'FAIL: a\n3 passed, 1 failed\n'
  f50_run "시험 트리가 아무 말 없이 죽으면 같은 실패가 아니다" 다름 '' 'FAIL: a\n3 passed, 1 failed\n'
  f50_run "FAIL 줄 뒤에 조용히 멈추면 같은 실패가 아니다" 다름 'FAIL: a\n' 'FAIL: a\n3 passed, 1 failed\n'
  f50_run "FAIL 줄 뒤에 다른 오류로 죽으면 같은 실패가 아니다" 다름 'FAIL: a\na.sh: line 3: x: unbound variable\n' 'FAIL: a\n3 passed, 1 failed\n'
  f50_run "두 묶음이 모두 아무 말도 없으면 같은 실패가 아니다" 다름 '' ''
  f50_end "베이스의 위반 가운데 일부만 남아도 같은 실패다" 같음 '나쁨 a\n위반 1건\n' '나쁨 a\n나쁨 b\n위반 2건\n'

  # UB is a base whose steps, goals and section fail in known ways, and UH on
  # top of it differs where a cell has to. The steps go through the real make.
  (
    cd "$W" || exit 1
    sgit checkout -q -b ub b1
    cat > Makefile <<'EOF'
V := $(shell echo 값)
same:
	@bash -c 'echo "FAIL: 하나 — $$PWD 11"; exit 1'
	@bad=1; \
	  test "$$bad" = 0 || { echo "FAIL 둘 $(V)" >&2; exit 1; }
	@echo "뒤 $(V)" > after.txt
diff:
	@bash d.sh
status:
	@bash e.sh
split:
	@bash o.sh
bpass:
	@bash p.sh
pass:
	@echo "$${ORCH_ROOT-없음} $${ROOT-없음} $${MAKEFLAGS-없음}" > "$${SEEN:-/dev/null}"
EOF
    printf 'echo "FAIL: d"\nexit 1\n' > d.sh
    printf 'echo "FAIL: e"\nexit 1\n' > e.sh
    printf 'echo "FAIL: o" >&2\necho "3 passed, 1 failed"\nexit 1\n' > o.sh
    printf 'exit 0\n' > p.sh
    mkdir -p goals.d
    printf 'g1\ng2\ng3\ng4\n' > goals.txt
    printf 'echo "FAIL: g1 — 3초"\nexit 1\n' > goals.d/g1.sh
    printf 'echo "FAIL: g2"\nexit 1\n' > goals.d/g2.sh
    printf '#!/usr/bin/env bash\n# fixture\n# --- section: s1 | group: g | covers: x | anchors: y ---\n# --- section: s3 | group: g | covers: x | anchors: y ---\n# end\n' > scripts/test-gate.sh
    printf 'echo "FAIL: s3 — 4"\nexit 1\n' > sections/s3.sh
    sgit add -A && sgit commit -q -m UB
    sgit checkout -q -b uh ub
    printf 'echo "FAIL: d"\necho "FAIL: 새 줄"\nexit 1\n' > d.sh
    printf 'echo "FAIL: e"\nexit 137\n' > e.sh
    printf 'echo "FAIL: o" >&2\nexit 1\n' > o.sh
    printf 'echo "FAIL: p"\nexit 1\n' > p.sh
    printf 'headonly:\n\t@false\n' >> Makefile
    printf 'g1\ng2\ng3\ng4\ng5\n' > goals.txt
    printf 'echo "FAIL: g3"\nexit 1\n' > goals.d/g3.sh
    sgit add -A && sgit commit -q -m UH
    sgit checkout -q h
  ) > /dev/null 2>&1 || bad "F50 픽스처 준비" "git 실패"
  local sub suh tuh logs
  sub=$(cd "$W" && git rev-parse ub)
  suh=$(cd "$W" && git rev-parse uh)
  tuh=$(cd "$W" && git rev-parse "uh^{tree}")
  logs="$T/head-logs"
  mkdir -p "$logs"
  printf 'FAIL: g1 — 9초\n' > "$logs/g1"
  printf 'FAIL: g2\nFAIL: g2 의 새 줄\n' > "$logs/g2"
  printf 'FAIL: g3\n' > "$logs/g3"
  printf 'FAIL: g4\n' > "$logs/g4"
  printf 'FAIL: g5\n' > "$logs/g5"
  v=/v/T/cc-test-tree.Ab12Cd/pool/job-2/tmp/cc-gate-oracle.Zx9kLm
  printf 'FAIL: s3 — 8\ntest-gate: 캡처 — %s (`--oracle-judge %s`)\n' "$v" "$v" > "$logs/s3"
  uv() {
    (cd "$W" && CC_TEST_TREE_GATE="$T/bin/gate" CC_TEST_TREE_MAKE="$T/bin/make" CC_TEST_SLOTS=0 \
      bash "$self" base-verdict --unrelated --base "$sub" --head "$suh" --expect "$tuh" "$@" 2> "$T/uv.err")
  }
  : > "$T/gate.log"; : > "$T/make.log"
  out=$(SEEN="$T/seen" ORCH_ROOT=/o ROOT=/r uv --steps same,diff,status,split,bpass,pass,headonly --goals g1,g2,g3,g4,g5 --sections s3 --head-logs "$logs")
  rc=$?
  # Some makes hand a continued line to the shell with the backslash, some join it.
  check "F50 종료 0, 단계의 명령 줄과 항목마다 한 줄" "$rc|$(printf '%s\n' "$out" | sed 's/; \\ /; /')" "0|명령	same	bash -c 'echo \"FAIL: 하나 — \$PWD 11\"; exit 1'
명령	same	bad=1;   test \"\$bad\" = 0 || { echo \"FAIL 둘 값\" >&2; exit 1; }
항목	same	같은 실패	안 함
명령	diff	bash d.sh
항목	diff	다른 실패	실패
명령	status	bash e.sh
항목	status	다른 실패	실패
명령	split	bash o.sh
항목	split	다른 실패	실패
명령	bpass	bash p.sh
항목	bpass	통과	실패
항목	pass	통과	통과
명령	headonly	false
항목	headonly	없음	실패
항목	g1	같은 실패	안 함
항목	g2	다른 실패	실패
항목	g3	통과	실패
항목	g4	통과	통과
항목	g5	없음	통과
항목	s3	같은 실패	안 함"
  check "F50 검사의 덮어쓰기 변수와 make 의 변수는 단계에 닿지 않는다" "$(cat "$T/seen")" "없음 없음 없음"
  check "F50 같은 변수가 풀의 잡에도 닿지 않는다" "$(grep -cE '^leak:' "$T/gate.log")|$(grep -cE '^leak:' "$T/make.log")" "0|0"
  # Under a load record the runs on the base's tree and the second runs on the
  # tested tree carry their own phase, and the names stay out of the items.
  rm -f "$T/load50"
  : > "$T/gate.log"; : > "$T/make.log"
  TT_LOAD_LOG="$T/load50" TT_LOAD_ATTEMPT=5-5 CC_CHECK_PUSH_LOAD_SAMPLE="20 8" uv --steps diff --goals g3 --head-logs "$logs" > /dev/null
  check "F50 부하 기록의 실패 줄은 단계 표지를 단다" "$(awk -F '\t' '$1 == "실패" { printf "%s %s %s;", $4, $7, $8 }' "$T/load50")" "diff 포화 재실행;diff 포화 베이스;g3 포화 재실행;"
  check "F50 부하 기록의 샘플 줄은 단계 표지를 단다" "$(awk -F '\t' '$1 == "샘플" { print $4, $7 }' "$T/load50" | uniq | tr '\n' ';')" "시작 재실행;시작 베이스;진행 베이스;진행 재실행;"
  check "F50 부하 기록의 이름이 항목에 닿지 않는다" "$(cat "$T/gate.log" "$T/make.log" | grep -cE '^leak:')" "0"
  rm -f "$logs/g1" "$logs/s3"
  out=$(uv --goals g1 --sections s3 --head-logs "$logs")
  check "F50 남긴 출력이 없는 항목은 판정하지 못한다" "$?|$out" "0|항목	g1	판정 못 함	실패
항목	s3	판정 못 함	실패"
  out=$(uv --steps same --goals g1 --head-logs "$logs" --deadline 1)
  check "F50 마감을 넘기면 남은 항목은 판정하지 못한다" "$?|$out" "0|항목	same	판정 못 함	안 함
항목	g1	판정 못 함	안 함"
  out=$(uv)
  check "F50 항목이 없으면 2" "$?|$out" "2|"
  out=$(uv --goals g1 --deadline 내일)
  check "F50 숫자가 아닌 마감은 2" "$?|$out" "2|"
  out=$(uv --goals g9)
  check "F50 모르는 항목은 1 이고 줄을 내지 않는다" "$?|$out" "1|"
  out=$(cd "$W" && bash "$self" base-verdict --base "$sub" --head "$suh" --expect "$tuh" --steps same 2>/dev/null)
  check "F50 --unrelated 없는 --steps 는 2" "$?|$out" "2|"

  # --- F40 항목 체크아웃과 재사용 --------------------------------------------------
  # The make double logs where each goal ran, what git PATH finds and whether
  # an inherited GIT_ALTERNATE_OBJECT_DIRECTORIES reached it; it reads
  # tracked.txt, and goal f1 fails. A volume where reads do not move the access
  # time records nothing, so both branches check the same number of things.
  sed "s|@T@|$T|g" > "$T/bin/rmake" <<'EOF'
#!/usr/bin/env bash
g="${2:-}"
printf '%s cwd=%s git=%s alt=%s\n' "$g" "$(pwd -P)" "$(command -v git)" "${GIT_ALTERNATE_OBJECT_DIRECTORIES-unset}" >> "@T@/rmake.log"
cat tracked.txt > /dev/null
[ "$g" != f1 ]
EOF
  chmod +x "$T/bin/rmake"
  mkdir -p "$T/emptyobj"
  # One pool of <goals> with reuse set to $2 and records under $T/rg; RPLF is
  # the TT_LAST_FAILED file.
  rp() {
    (cd "$W" && env CC_TEST_TREE_MAKE="$T/bin/rmake" CC_TEST_TREE_GATE="$T/bin/gate" GIT_ALTERNATE_OBJECT_DIRECTORIES="$T/emptyobj" bash -c '
      . "$1"; cd "$2" && tt_clone > /dev/null && TT_COMMIT=$(tt_git rev-parse HEAD) && TT_TREE=$(tt_git rev-parse "HEAD^{tree}") \
        && tt_checkout "$TT_COMMIT" && TT_JOBS=2 && TT_REUSE="$5" && TT_REUSE_GDIR="$3" && TT_REUSE_COMMIT="$TT_COMMIT" \
        && TT_LAST_FAILED="${RPLF:-}" && tt_pool_run "" "$4" > /dev/null; printf "rc=%s reused=%s\n" "$?" "$TT_REUSED"; tt_cleanup' _ "$self" "$W" "$T/rg" "$1" "$2")
  }
  v=0
  if tr_canary "$T/probe"; then v=1; fi
  : > "$T/rmake.log"
  out=$(rp r1,f1 1 2> "$T/rp.err")
  check "F40 첫 실행: 실패 목표가 풀을 실패시키고 재사용은 없다" "$out" "rc=1 reused="
  check "F40 목표는 항목 체크아웃에서 돈다" "$(grep -c '^r1 cwd=.*/items/[0-9]* ' "$T/rmake.log")" "1"
  has "F40 항목 환경의 PATH 맨 앞에 git 감시 꼴" "$(grep '^r1 ' "$T/rmake.log")" ".shim/git "
  has "F40 항목 환경은 GIT_ALTERNATE_OBJECT_DIRECTORIES 를 지운다" "$(grep '^r1 ' "$T/rmake.log")" "alt=unset"
  check "F40 실패한 목표는 기록이 없다" "$([ -e "$T/rg/cc-cmds-check-push-items/make:f1" ] && echo 있음 || echo 없음)" "없음"
  : > "$T/rmake.log"
  out=$(rp r1 1 2> "$T/rp.err")
  if [ "$v" = 1 ]; then
    check "F40 다음 실행은 통과 기록으로 재사용한다" "$out|$(wc -l < "$T/rmake.log" | tr -d ' ')" "rc=0 reused=make:r1|0"
    has "F40 재사용 줄" "$(cat "$T/rp.err")" "test-tree: 재사용 make:r1 ← "
    hasnt "F40 재사용한 목표는 자리를 잡거나 끝 줄을 남기지 않는다" "$(cat "$T/rp.err")" "끝 — 목표 r1"
    hasnt "F40 같은 트리로 다시 쓴 재사용 줄에는 릴리스 차이 꼬리가 없다" "$(cat "$T/rp.err")" "릴리스 차이"
  else
    check "F40 카나리아 정지 볼륨: 다음 실행도 돈다" "$out|$(wc -l < "$T/rmake.log" | tr -d ' ')" "rc=0 reused=|1"
    hasnt "F40 카나리아 정지 볼륨: 재사용 줄이 없다" "$(cat "$T/rp.err")" "재사용 make:r1"
    hasnt "F40 카나리아 정지 볼륨: 릴리스 차이 꼬리도 없다" "$(cat "$T/rp.err")" "릴리스 차이"
    has "F40 카나리아 정지 볼륨: 기록하지 않는다는 줄" "$(cat "$T/rp.err")" "기록하지 않는다"
  fi
  rm -rf "$T/rg"
  : > "$T/rmake.log"
  # Only a cwd that is itself an item checkout counts: this self-test may run
  # inside check-push's own item checkout, so the shared clone's path can hold
  # an /items/ component too.
  out=$(rp r1 0 2> "$T/rp.err")
  check "F40 끈 실행은 공유 복제본에서 돌고 기록하지 않는다" "$out|$(grep -c ' cwd=[^ ]*/items/[0-9]* ' "$T/rmake.log")|$([ -e "$T/rg" ] && echo 있음 || echo 없음)" "rc=0 reused=|0|없음"
  rm -f "$T/probe".*

  # --- F42 레인 기록과 재사용 ------------------------------------------------------
  # A fixture of its own: sections l1..l3, each reading its own tracked file
  # rl<n>.txt, and unread.txt, which no section reads. The gate double answers
  # --cut-digest from a file outside the clone (lcut) and logs every call; the
  # shard double gives one lane per section. Marker files outside the clone make
  # a section fail, call git, wait, or make the double drop or miscount its total
  # line. A volume where reads do not move the access time records nothing, so
  # each case checks the same number of things on both branches.
  sed "s|@T@|$T|g" > "$T/bin/lgate" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --sections)
    if [ "${3:-}" = --cut-digest ]; then
      printf 'dig:%s\n' "$2" >> "@T@/lgate.log"
      if command -v sha256sum > /dev/null 2>&1; then
        printf '%s|%s' "$(cat "@T@/lcut" 2>/dev/null)" "$2" | sha256sum | cut -d' ' -f1
      else
        printf '%s|%s' "$(cat "@T@/lcut" 2>/dev/null)" "$2" | shasum -a 256 | cut -d' ' -f1
      fi
      exit 0
    fi
    printf 'run:%s\n' "$2" >> "@T@/lgate.log"
    n=0
    rc=0
    failed=""
    for id in $(printf '%s' "$2" | tr ',' ' '); do
      printf 'GATE-RUN %s\n' "$id"
      if bash "sections/$id.sh"; then n=$((n + 1)); else rc=1; failed="${failed:+$failed,}$id"; fi
    done
    [ -z "$failed" ] || printf 'test-gate: 실패한 절만 다시 — bash scripts/test-gate.sh --sections %s\n' "$failed"
    [ ! -f "@T@/lnotot" ] || exit "$rc"
    if [ -f "@T@/lfailtot" ]; then printf 'test-gate: %s passed, 1 failed\n' "$n"; exit 0; fi
    [ "$rc" != 0 ] || printf 'test-gate: %s passed, 0 failed\n' "$n"
    exit "$rc" ;;
esac
exit 0
EOF
  sed "s|@T@|$T|g" > "$T/bin/lshard" <<'EOF'
#!/usr/bin/env bash
printf 'shard:%s\n' "$*" >> "@T@/lgate.log"
only=""
while [ $# -gt 0 ]; do
  case "$1" in --only) only="$2"; shift 2 ;; *) shift ;; esac
done
k=0
for id in $(printf '%s' "$only" | tr ',' ' '); do
  k=$((k + 1))
  printf '%s\t-\t%s\n' "$k" "$id"
done
EOF
  chmod +x "$T/bin/lgate" "$T/bin/lshard"
  LW="$T/lwork"
  mkdir -p "$LW/sections"
  for v in l1 l2 l3; do
    printf '%s\n' "$v" > "$LW/r$v.txt"
    cat > "$LW/sections/$v.sh" <<EOF
cat r$v.txt > /dev/null
[ ! -f "$T/lfail-$v" ] || exit 1
[ ! -f "$T/lgit-$v" ] || git rev-parse HEAD > /dev/null
if [ -f "$T/lslow-$v" ]; then
  . "$(dirname "$self")/wait-fixture.sh"
  wait_until test -f "$T/lgo" || true
fi
exit 0
EOF
  done
  printf 'u\n' > "$LW/unread.txt"
  (cd "$LW" && sgit init -q && sgit add -A && sgit commit -q -m L) > /dev/null 2>&1 || bad "F42 픽스처 준비" "git 실패"
  # One run of sections <secs> as process <tag> with reuse set to <reuse>,
  # through tt_run_items at LJOBS jobs (default 2), records under $T/lg and
  # LLF the TT_LAST_FAILED file. Start
  # it with `&` or in a subshell: it execs, so a TERM sent to $! reaches it.
  lrun() {
    local tag="$1" secs="$2" re="$3"
    shift 3
    cd "$LW" || exit 2
    exec env CC_TEST_TREE_GATE="$T/bin/lgate" CC_TEST_TREE_SHARD="$T/bin/lshard" "$@" bash -c '
      . "$1"; trap "tt_cleanup; exit 143" TERM; cd "$2" && tt_clone > /dev/null && TT_COMMIT=$(tt_git rev-parse HEAD) \
        && TT_TREE=$(tt_git rev-parse "HEAD^{tree}") && tt_checkout "$TT_COMMIT" && TT_JOBS="${LJOBS:-2}" && TT_REUSE="$5" \
        && TT_LAST_FAILED="${LLF:-}" && TT_REUSE_GDIR="$3" && TT_REUSE_COMMIT="$TT_COMMIT" && tt_run_items "$4" "" > /dev/null
      printf "rc=%s reused=%s\n" "$?" "$TT_REUSED_SECTIONS"; tt_cleanup' _ "$self" "$LW" "$T/lg" "$secs" "$re" \
      > "$T/lr-$tag.out" 2> "$T/lr-$tag.err"
  }
  # `<rc>|<reused sections, sorted>|<lanes the double ran>` of run <tag>.
  lres() {
    local o
    o=$(cat "$T/lr-$1.out")
    printf '%s|%s|%s' "${o%% *}" "$(printf '%s' "${o#* reused=}" | tr ',' '\n' | LC_ALL=C sort | paste -s -d , -)" "$(grep -c '^run:' "$T/lgate.log")"
  }
  # Finished records only: the writer's temporary file is a dot file until it
  # is renamed into place.
  lrecs() { find "$T/lg" -path '*/lane/*' -type f ! -name '.*' 2>/dev/null | wc -l | tr -d ' '; }
  lcommit() { (cd "$LW" && printf '%s\n' "$2" > "$1" && sgit commit -q -am "$2") > /dev/null 2>&1; }
  lv=0
  if tr_canary "$T/lprobe"; then lv=1; fi
  rm -f "$T/lprobe".*

  : > "$T/lgate.log"
  (lrun A l1,l2,l3 1)
  if [ "$lv" = 1 ]; then
    check "F42 첫 실행은 레인 셋을 돌려 셋을 기록한다" "$(lres A)|$(lrecs)" "rc=0||3|3"
  else
    check "F42 카나리아 정지 볼륨: 첫 실행은 레인 셋을 돌리고 기록하지 않는다" "$(lres A)|$(lrecs)" "rc=0||3|0"
  fi
  : > "$T/lgate.log"
  (lrun B l1,l2,l3 1)
  if [ "$lv" = 1 ]; then
    check "F42 두 번째 실행은 절을 돌리지 않고 셋 모두 다시 쓴다" "$(lres B)" "rc=0|l1,l2,l3|0"
    has "F42 재사용 절 줄" "$(cat "$T/lr-B.err")" "test-tree: 재사용 절 l1 ← "
    has "F42 다시 쓴 절 수 요약" "$(cat "$T/lr-B.err")" "test-tree: 다시 쓴 절 3개 — 남은 절 없음"
    hasnt "F42 같은 트리로 다시 쓴 재사용 절 줄에는 릴리스 차이 꼬리가 없다" "$(cat "$T/lr-B.err")" "릴리스 차이"
  else
    check "F42 카나리아 정지 볼륨: 두 번째 실행도 돈다" "$(lres B)" "rc=0||3"
    has "F42 카나리아 정지 볼륨: 기록하지 않는다는 줄" "$(cat "$T/lr-B.err")" "기록하지 않는다"
    hasnt "F42 카나리아 정지 볼륨: 다시 쓴 절이 없다" "$(cat "$T/lr-B.err")" "다시 쓴 절"
    hasnt "F42 카나리아 정지 볼륨: 릴리스 차이 꼬리도 없다" "$(cat "$T/lr-B.err")" "릴리스 차이"
  fi
  check "F42 컷 다이제스트는 절 집합마다 한 번 계산한다" "$(grep -c '^dig:' "$T/lgate.log")" "3"

  lcommit unread.txt u2
  : > "$T/lgate.log"
  (lrun C l1,l2,l3 1)
  if [ "$lv" = 1 ]; then
    check "F42 읽지 않은 파일만 바뀐 커밋은 셋 모두 다시 쓴다" "$(lres C)" "rc=0|l1,l2,l3|0"
  else
    check "F42 카나리아 정지 볼륨: 읽지 않은 파일만 바뀌어도 돈다" "$(lres C)" "rc=0||3"
  fi

  lcommit rl2.txt l2b
  : > "$T/lgate.log"
  (lrun D l1,l2,l3 1)
  if [ "$lv" = 1 ]; then
    check "F42 읽은 파일이 바뀐 레인만 다시 돈다" "$(lres D)|$(grep '^run:' "$T/lgate.log")" "rc=0|l1,l3|1|run:l2"
  else
    check "F42 카나리아 정지 볼륨: 읽은 파일이 바뀌면 셋이 돈다" "$(lres D)" "rc=0||3"
  fi

  printf 'x\n' > "$T/lcut"
  : > "$T/lgate.log"
  (lrun E l1,l2,l3 1)
  check "F42 컷 다이제스트가 바뀌면 셋이 다시 돈다" "$(lres E)" "rc=0||3"

  rm -rf "$T/lg"
  touch "$T/lfail-l1"
  : > "$T/lgate.log"
  (lrun F l1,l2,l3 1)
  rm -f "$T/lfail-l1"
  if [ "$lv" = 1 ]; then
    check "F42 실패한 레인은 기록하지 않고 통과한 둘만 기록한다" "$(lres F)|$(lrecs)" "rc=1||3|2"
  else
    check "F42 카나리아 정지 볼륨: 실패한 레인이 풀을 실패시키고 기록이 없다" "$(lres F)|$(lrecs)" "rc=1||3|0"
  fi

  rm -rf "$T/lg"
  touch "$T/lnotot"
  : > "$T/lgate.log"
  (lrun G l1,l2,l3 1)
  rm -f "$T/lnotot"
  check "F42 종료 0 이어도 합계 줄이 없으면 실패이고 기록하지 않는다" "$(lres G)|$(lrecs)" "rc=1||3|0"

  touch "$T/lfailtot"
  : > "$T/lgate.log"
  (lrun H l1,l2,l3 1)
  rm -f "$T/lfailtot"
  check "F42 종료 0 이어도 합계 줄이 실패를 세면 실패이고 기록하지 않는다" "$(lres H)|$(lrecs)" "rc=1||3|0"

  rm -rf "$T/lg"
  touch "$T/lgit-l3"
  (lrun I l1,l2,l3 1)
  : > "$T/lgate.log"
  (lrun J l1,l2,l3 1)
  if [ "$lv" = 1 ]; then
    check "F42 git 을 부른 레인도 같은 트리·커밋이면 다시 쓴다" "$(lres J)" "rc=0|l1,l2,l3|0"
  else
    check "F42 카나리아 정지 볼륨: git 을 부른 레인도 다시 돈다" "$(lres J)" "rc=0||3"
  fi
  lcommit unread.txt u3
  : > "$T/lgate.log"
  (lrun K l1,l2,l3 1)
  rm -f "$T/lgit-l3"
  if [ "$lv" = 1 ]; then
    check "F42 git 을 부른 레인은 커밋이 바뀌면 다시 돈다" "$(lres K)|$(grep '^run:' "$T/lgate.log")" "rc=0|l1,l2|1|run:l3"
  else
    check "F42 카나리아 정지 볼륨: 커밋이 바뀌면 셋이 돈다" "$(lres K)" "rc=0||3"
  fi

  rm -rf "$T/lg"
  : > "$T/lgate.log"
  (lrun L l1,l2,l3 0)
  check "F42 CHECK_PUSH_REUSE=0 은 기록도 판정도 없다" "$(lres L)|$([ -e "$T/lg" ] && echo 있음 || echo 없음)" "rc=0||3|없음"
  : > "$T/lgate.log"
  (lrun M l1,l2,l3 1 LJOBS=1)
  check "F42 CHECK_PUSH_JOBS=1 은 한 번에 돌고 기록도 판정도 없다" "$(lres M)|$([ -e "$T/lg" ] && echo 있음 || echo 없음)" "rc=0||1|없음"

  # Killed after one lane ended: the lane that ended is recorded, the two that
  # were still waiting are not, and the run started again reuses only it.
  rm -f "$T/lgo"
  touch "$T/lslow-l2" "$T/lslow-l3"
  : > "$T/lgate.log"
  lrun N l1,l2,l3 1 &
  v=$!
  lrec_one() { [ "$(lrecs)" -ge 1 ]; }
  lruns_three() { [ "$(grep -c '^run:' "$T/lgate.log")" -ge 3 ]; }
  if [ "$lv" = 1 ]; then
    wait_until lrec_one || true
  else
    wait_until lruns_three || true
  fi
  kill -TERM "$v" 2>/dev/null
  wait "$v"
  touch "$T/lgo"
  rm -f "$T/lslow-l2" "$T/lslow-l3"
  check "F42 죽인 실행은 끝난 레인만 기록을 남긴다" "$(lrecs)" "$lv"
  : > "$T/lgate.log"
  (lrun O l1,l2,l3 1)
  if [ "$lv" = 1 ]; then
    check "F42 다시 띄운 실행은 끝난 레인만 다시 쓴다" "$(lres O)" "rc=0|l1|2"
  else
    check "F42 카나리아 정지 볼륨: 다시 띄운 실행은 셋을 돈다" "$(lres O)" "rc=0||3"
  fi

  # --- F43 지난 실패 먼저 ----------------------------------------------------------
  # The gate double answers --estimate with rc7 and q1 short and the others
  # long, so without a record the long goals start first. One job at a time, so
  # the S lines are the start order.
  sed "s|@T@|$T|g" > "$T/bin/egate" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" != --estimate ] || printf 'make:rc7\t1\nmake:q1\t1\nmake:w9\t100\nmake:w8\t90\n'
exit 0
EOF
  chmod +x "$T/bin/egate"
  # A pool of <goals> against record <file>; prints `<rc>|<start order>`.
  lf() {
    local goals="$1" file="$2"
    shift 2
    : > "$T/slot.log"
    (sp LF "$goals" CC_TEST_SLOTS=0 CC_TEST_TREE_GATE="$T/bin/egate" SPJOBS=1 SPLF="$file" "$@")
    printf '%s|%s' "$(cat "$T/sp-LF.out")" "$(awk '$1 == "S" { printf "%s ", $2 }' "$T/slot.log")"
  }
  # The record <file> without its times.
  lfnames() { cut -f 2,3 "$1" 2>/dev/null | tr '\t\n' ': '; }
  mkdir -p "$T/lfa" "$T/lfb"
  out=$(lf w9,w8,rc7 "$T/lfa/f")
  check "F43 기록이 없으면 예상 긴 순이다" "$out" "rc=1|w9 w8 rc7 "
  check "F43 실패한 목표가 기록된다" "$(lfnames "$T/lfa/f")" "목표:rc7 "
  check "F43 기록 한 줄은 시각·종류·이름이고 임시 파일이 남지 않는다" \
    "$(grep -cE "^[0-9]+$(printf '\t')목표$(printf '\t')rc7\$" "$T/lfa/f")|$(ls -A "$T/lfa")" "1|f"
  out=$(lf w9,w8,rc7 "$T/lfa/f")
  check "F43 기록된 목표는 예상이 짧아도 먼저 뜬다" "$out" "rc=1|rc7 w9 w8 "
  check "F43 다시 실패해도 항목마다 한 줄이다" "$(lfnames "$T/lfa/f")" "목표:rc7 "
  out=$(lf w9,w8,rc7 "$T/lfb/f")
  check "F43 다른 파일의 기록은 읽지 않는다" "$out" "rc=1|w9 w8 rc7 "
  out=$(lf rc7,w9 "$T/lfb/f" SPFF=1)
  check "F43 조기 종료: 실패만 남고 시작하지 않은 목표는 적지 않는다" "$out|$(lfnames "$T/lfb/f")" "rc=1|rc7 |목표:rc7 "

  printf '%s\t목표\tq1\n%s\t목표\tother\n' "$(date +%s)" "$(date +%s)" > "$T/lfa/f"
  out=$(lf w9,q1 "$T/lfa/f")
  check "F43 통과하면 그 항목만 지운다" "$out|$(lfnames "$T/lfa/f")" "rc=0|q1 w9 |목표:other "
  printf '%s\t목표\tlong\n%s\t목표\tw9\n' "$(date +%s)" "$(date +%s)" > "$T/lfa/f"
  before=$(cat "$T/lfa/f")
  out=$(lf long,w9 "$T/lfa/f" SPDL=4 CC_CHECK_PUSH_STOP_GRACE=1)
  check "F43 미완: 끊긴 목표와 시작하지 않은 목표의 기록이 그대로 남는다" "${out%%|*}|$(cat "$T/lfa/f")" "rc=5|$before"
  printf '%s\t목표\tq1\n깨진 줄\n\t목표\tq1\nx\t목표\tq1\n%s\t잡\tq1\n%s\t목표\tq1\n' "$(( $(date +%s) - 90000 ))" "$(date +%s)" "$(( $(date +%s) + 90000 ))" > "$T/lfa/f"
  out=$(lf w9,q1 "$T/lfa/f")
  check "F43 24시간 넘은 줄·깨진 줄·앞선 시각의 줄은 무시한다" "$out" "rc=0|w9 q1 "
  rm -rf "$T/lfa/f"
  mkdir "$T/lfa/f"
  out=$(lf w9,rc7 "$T/lfa/f")
  check "F43 읽지 못하는 기록이면 지금 순서로 돌고 판정이 같다" "$out|$(ls -A "$T/lfa/f")" "rc=1|w9 rc7 |"
  out=$(lf w9,rc7 "$T/nodir/f")
  check "F43 쓰지 못해도 판정이 같다" "$out|$([ -e "$T/nodir" ] && echo 있음 || echo 없음)" "rc=1|w9 rc7 |없음"
  hasnt "F43 쓰지 못한 까닭을 표준 오류에 내지 않는다" "$(cat "$T/sp-LF.err")" "nodir"
  out=$(lf w9,rc7 "")
  check "F43 TT_LAST_FAILED 가 비면 파일이 생기지 않는다" "$out|$(find "$T" -name '*last-failed*' | wc -l | tr -d ' ')" "rc=1|w9 rc7 |0"
  rm -rf "$T/lfa/f"
  : > "$T/rmake.log"
  out=$(rp r1 1 2> "$T/rp.err")
  printf '%s\t목표\tr1\n' "$(date +%s)" > "$T/lfa/f"
  out=$(RPLF="$T/lfa/f" rp r1 1 2> "$T/rp.err")
  check "F43 재사용한 목표도 지운다" "${out%% *}|$(lfnames "$T/lfa/f")" "rc=0|"
  rm -rf "$T/rg"

  # Lanes: one section each, two at a time, so the last one starts only after
  # another ended.
  rm -rf "$T/lg" "$T/lfa/f"
  : > "$T/lgate.log"
  (lrun P l1,l2,l3 0 LLF="$T/lfa/f")
  check "F43 기록이 없으면 레인은 놓인 차례다" "$(grep '^run:' "$T/lgate.log" | tail -n 1)" "run:l3"
  printf '%s\t절\tl3\n' "$(date +%s)" > "$T/lfa/f"
  touch "$T/lfail-l3"
  : > "$T/lgate.log"
  (lrun P l1,l2,l3 0 LLF="$T/lfa/f")
  rm -f "$T/lfail-l3"
  check "F43 기록된 절을 담은 레인이 먼저 뜨고 다시 실패하면 남는다" \
    "$(grep '^run:' "$T/lgate.log" | tail -n 1)|$(lfnames "$T/lfa/f")" "run:l2|절:l3 "
  (lrun P l1,l2,l3 0 LLF="$T/lfa/f")
  check "F43 레인이 통과하면 담은 절을 지운다" "$(lfnames "$T/lfa/f")" ""
  (lrun P l1,l2,l3 1 LLF="$T/lfa/f")
  printf '%s\t절\tl2\n' "$(date +%s)" > "$T/lfa/f"
  (lrun P l1,l2,l3 1 LLF="$T/lfa/f")
  check "F43 재사용한 절도 지운다" "$(lfnames "$T/lfa/f")" ""
  printf '%s\t절\tl2\n' "$(date +%s)" > "$T/lfa/f"
  before=$(cat "$T/lfa/f")
  (lrun P l1,l2,l3 0 LJOBS=1 LLF="$T/lfa/f")
  check "F43 CHECK_PUSH_JOBS=1 의 직렬 경로는 기록을 건드리지 않는다" "$(cat "$T/lfa/f")" "$before"
  TT_PJ_KIND=(lane); TT_PJ_ARG=("a1,b2")
  check "F43 레인은 담은 절 하나로 우선이 되고 이름의 일부로는 되지 않는다" \
    "$(tt_pool_first 0 ",x,b2," ",")$(tt_pool_first 0 ",b,a1x," ",a1,")" "01"

  # --- F28 repro side ---------------------------------------------------------
  out=$(find "$T/tmp" -maxdepth 1 -name 'cc-test-tree.*' | wc -l | tr -d ' ')
  check "F28 repro(판정, 5, 6)·base-verdict(판정, 3~6)와 라이브러리 뒤 TMPDIR 에 cc-test-tree.* 가 없다" "$out" "0"

  # --- the load on a host without sysctl ----------------------------------------
  # A Linux remote has no `sysctl vm.loadavg`; /proc/loadavg gives load1, and the
  # two lines read as sysctl's do.
  printf '3.25 2.00 1.00 4/567 8910\n' > "$T/loadavg"
  out=$(tt_load_proc "$T/loadavg"); rc=$?
  check "/proc/loadavg 꼴에서 load1 과 코어 수 두 줄을 낸다" "$rc $(printf '%s\n' "$out" | sed -n 1p)|$(printf '%s\n' "$out" | sed -n 2p)" "0 { 3.25 0.00 0.00 }|$(getconf _NPROCESSORS_ONLN)"
  out=$(tt_load_proc "$T/no-loadavg"); rc=$?
  check "/proc/loadavg 가 없으면 1 이고 아무것도 내지 않는다" "$rc|$out" "1|"

  rm -rf "$T"
  printf 'test-tree self-test: %d passed, %d failed\n' "$passed" "$failed"
  # A floor on the count, so a refactor that silently skips cases cannot pass.
  if [ "$passed" -lt 291 ]; then
    printf 'test-tree self-test: 통과 수 %d 가 하한 291 에 못 미칩니다\n' "$passed" >&2
    return 1
  fi
  [ "$failed" = "0" ]
}

# --- main --------------------------------------------------------------------

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  # Run directly, this file clears what a pipeline stage exported to it, the
  # same way every gate-family suite does. The line sits inside this guard and
  # not at the top, because scripts/check-push.sh sources this file and then
  # reads `CC_PIPELINE_RUN_ID` to choose its unattended merge mode; a top-level
  # line would clear it the moment the library is sourced. It stays unindented
  # because the meta suite's leak census matches the whole line, and asserts it
  # sits after this guard.
for v in $(compgen -e | grep '^CC_PIPELINE_' || true); do unset "$v"; done
  case "${1:-}" in
    ci-base) shift; tt_cli_ci_base "$@"; exit $? ;;
    repro) shift; tt_cli_repro "$@"; exit $? ;;
    base-verdict) shift; tt_cli_base_verdict "$@"; exit $? ;;
    --self-test) tt_self_test; exit $? ;;
    --self-test-probe) shift; tt_st_probe "$@"; exit $? ;;
    *) tt_cli_usage; exit 2 ;;
  esac
fi
