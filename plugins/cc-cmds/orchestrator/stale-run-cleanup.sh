#!/usr/bin/env bash
# stale-run-cleanup.sh — closes the runs nobody will finish and removes the
# worktrees finished runs left behind, from a list a person has read.
#
#   stale-run-cleanup.sh list  [--out <dir>] [--run-root <dir>] [--now <epoch>]
#   stale-run-cleanup.sh apply <apply file>
#
# `list` judges every open run of the host and every pipeline worktree of the
# repositories the runs name, and writes three files: `list.txt` to read,
# `apply.tsv` with the lines the tool recommends, and `candidates.tsv` with the
# lines a person may move into it. It changes no run, ledger, worktree or
# repository.
#
#   --out        default ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/stale-run-cleanup/<UTC time>
#   --run-root, --now   passed on to `fleet-census.sh`
#
# `apply` does only what the lines of the file say, and judges each line again
# before it acts: a run is closed only when its close verdict is still the one
# on the line, a worktree is removed only without force. A branch, a pull
# request, a ledger and a run directory are never deleted.
#
# EXIT: 0 processed to the end, lines skipped by a rule included · 1 the census
# failed, a result file could not be written, or a close or a removal that was
# tried failed · 2 a wrong argument or a malformed apply file, nothing changed ·
# 3 `apply` called inside a pipeline, nothing changed.
#
# NOTHING PRINTS A REMOTE URL OR git'S AND gh'S ERROR TEXT: either may carry a
# credential. Only exit codes are reported.
#
# Compatibility: bash 3.2, BSD and GNU tools.

set -uo pipefail
unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX

tool_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=liveness.sh
. "$tool_dir/liveness.sh"

GATE="${CC_STALE_CLEANUP_GATE:-$tool_dir/gate.sh}"
STATE_ROOT="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds"
APPLY_HEADER='cc-stale-run-cleanup-apply v1'
STATE_WORKERS=8
PR_LIMIT=1000
TAB=$'\t'
HEX=0123456789abcdef
RUN_NAME_RE="-run-([0-9]{8}-[$HEX]{8})-"
RUN_ID_RE="[0-9]{8}-[$HEX]{8}"

T=""
DONE_TMP=""
START_DIR=$(pwd -P 2>/dev/null) || START_DIR=""
CALLER_UMASK=$(umask)

usage_error() {
  printf 'stale-run-cleanup.sh: %s\n' "$1" >&2
  printf 'usage: stale-run-cleanup.sh list [--out <dir>] [--run-root <dir>] [--now <epoch>]\n' >&2
  printf '       stale-run-cleanup.sh apply <apply file>\n' >&2
  exit 2
}

fail() { printf 'stale-run-cleanup.sh: %s\n' "$1" >&2; exit 1; }

cleanup() {
  [ -z "$DONE_TMP" ] || rm -f "$DONE_TMP"
  [ -z "$T" ] || rm -rf "$T"
}

make_scratch() {
  trap cleanup EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  T=$(mktemp -d "${TMPDIR:-/tmp}/cc-stale-cleanup.XXXXXX") || fail "임시 디렉터리를 만들지 못했습니다"
}

# The texts compared below are paths and Korean field names; bytes are enough
# and a byte sequence that is not text must not stop the read.
cawk() { LC_ALL=C awk "$@"; }

git_read() {
  # git_read <dir> <git argument>... — a git read in another directory.
  local d="$1"; shift
  ( cd "$d" 2>/dev/null && GIT_OPTIONAL_LOCKS=0 git -c core.quotePath=false "$@" ) 2>/dev/null </dev/null
}

is_number() { case "$1" in ''|*[!0123456789]*) return 1 ;; esac; }
is_run_id() { [[ "$1" =~ ^${RUN_ID_RE}$ ]]; }
unless_dash() { [ "$1" = - ] || printf '%s' "$1"; }
utc_stamp() { date -u +%Y%m%dT%H%M%SZ; }

# --------------------------------------------------------------------------
# The census
# --------------------------------------------------------------------------

census_ok() {
  # census_ok <file> — the output is a census in the version this tool reads.
  cawk -F'\t' '
    NR == 1 { if (NF != 2 || $1 != "cc-fleet-census v1") bad = 1; next }
    { if (NF != 9) bad = 1; for (i = 1; i <= NF; i++) if ($i == "") bad = 1 }
    END { exit (NR == 0 || bad) ? 1 : 0 }' "$1"
}

census_row() {
  # census_row <run id> — C_* from that run's row; 1 when it has none.
  C_ID="" C_LIVE="" C_BASIS="" C_IDLE="" C_DEADLINE="" C_VERDICT="" C_LEDGER="" C_MANIFEST="" C_DIR=""
  IFS="$TAB" read -r C_ID C_LIVE C_BASIS C_IDLE C_DEADLINE C_VERDICT C_LEDGER C_MANIFEST C_DIR <<EOF
$(K="$1" cawk -F'\t' 'NR > 1 && $1 == ENVIRON["K"] { print; exit }' "$T/census")
EOF
  [ -n "$C_ID" ]
}

collect_claims() {
  # collect_claims — "<run id><TAB><path>" into $T/claims for every worktree a
  # `segment` row of an open run names, in the spelling of the row and resolved.
  local id live basis idle dl verdict ledger rest p r
  : > "$T/claims.raw"
  while IFS="$TAB" read -r id live basis idle dl verdict ledger rest; do
    [ "$id" != 'cc-fleet-census v1' ] || continue
    [ "$verdict" != 종단 ] && [ "$ledger" != - ] || continue
    # A run this very execution closed no longer holds anything.
    [ ! -s "$ROOT/$id/done" ] || continue
    ID="$id" cawk '
      index($0, "- `segment` | ") == 1 {
        n = split($0, f, / \| /); k = "워크트리="
        for (i = 2; i <= n; i++) if (index(f[i], k) == 1) {
          v = substr(f[i], length(k) + 1)
          if (v != "" && !seen[v]++) print ENVIRON["ID"] "\t" v
        }
      }' "$ledger" 2>/dev/null >> "$T/claims.raw"
  done < "$T/census"
  while IFS="$TAB" read -r id p; do
    printf '%s\t%s\n' "$id" "$p"
    r=$(cd "$p" 2>/dev/null && pwd -P) || continue
    [ "$r" = "$p" ] || printf '%s\t%s\n' "$id" "$r"
  done < "$T/claims.raw" > "$T/claims"
}

# --------------------------------------------------------------------------
# Runs
# --------------------------------------------------------------------------

close_way() {
  # close_way <run dir> <close verdict> — `동사` when the gate's verb closes the
  # run, `한줄` when only a `done` line can: the verb needs a manifest it can
  # read, and a run pinned to a copy without the verb is closed the same way.
  if [ "$2" = 판독불가 ] || pinned_without_verb "$1"; then printf '한줄'; else printf '동사'; fi
}

pinned_without_verb() {
  [ -e "$1/plugin-pin" ] || return 1
  ! grep -q '^gate_verb_end_abandoned()' "$1/plugin/cc-cmds/orchestrator/gate.sh" 2>/dev/null
}

has_run_row() { [ -f "$1" ] && [ -r "$1" ] && grep -q '^- `run`' "$1" 2>/dev/null; }

terminal_basis() {
  # terminal_basis <run id> <close verdict, or empty> <ledger|-> — B_KIND, why the
  # run is over, or empty with the reason it is not in B_NOTE.
  local dir="$ROOT/$1"
  B_KIND="" B_NOTE=""
  if [ -s "$dir/done" ]; then B_KIND='done' B_NOTE='끝난 런(done)'; return 0; fi
  if [ -e "$dir" ] || [ -L "$dir" ]; then
    if [ "$2" = 종단 ]; then B_KIND=종단판정 B_NOTE='종결 판정이 종단'; return 0; fi
    B_NOTE="런이 종단이 아님(${2:-판정 없음})"
    return 1
  fi
  if [ "$3" != - ] && [ "${3##*/}" = "$1.md" ] && has_run_row "$3"; then
    B_KIND=회수
    if cawk 'index($0, "- `자율 승인` | ") == 1 && index($0, " | 결정=종료 | ") { f = 1; exit }
             END { exit f ? 0 : 1 }' "$3" 2>/dev/null; then
      B_NOTE='회수됨, 종료 행 있음'
    else
      B_NOTE='회수됨, 종료 행 없음'
    fi
    return 0
  fi
  B_NOTE='런 디렉터리가 없고 run 행이 있는 원장도 찾지 못함'
  return 1
}

# --------------------------------------------------------------------------
# Worktrees
# --------------------------------------------------------------------------

worktree_records() {
  # worktree_records <dir> <out> <odd> — the repository's worktrees, main first,
  # as "<path><TAB><head|-><TAB><branch ref|-><TAB><locked 0|1>". A path a line
  # of tab-separated fields cannot hold goes to <odd>, quoted. 1 when the list
  # does not read, 2 when the main worktree's own path is such a path.
  local line p="" head=- branch=- lock=0 first=1 rc=0
  if ! git_read "$1" worktree list --porcelain -z > "$T/porcelain"; then
    git_read "$1" worktree list --porcelain > "$T/porcelain.nl" || return 1
    tr '\n' '\0' < "$T/porcelain.nl" > "$T/porcelain"
  fi
  : > "$2"
  # The record's own terminator, added once more, flushes the last record.
  printf '\0' >> "$T/porcelain"
  while IFS= read -r -d '' line; do
    case "$line" in
      'worktree '*) p=${line#worktree } ;;
      'HEAD '*) head=${line#HEAD } ;;
      'branch '*) branch=${line#branch } ;;
      locked|'locked '*) lock=1 ;;
      '')
        [ -n "$p" ] || continue
        case "$p" in
          *"$TAB"*|*$'\n'*) [ "$first" = 0 ] || rc=2; printf '%q\n' "$p" >> "$3" ;;
          *) printf '%s\t%s\t%s\t%s\n' "$p" "$head" "$branch" "$lock" >> "$2" ;;
        esac
        first=0 p="" head=- branch=- lock=0 ;;
    esac
  done < "$T/porcelain"
  [ "$first" = 0 ] || return 1
  return "$rc"
}

name_run_id() {
  # name_run_id <path> — the run id of a folder named `…-run-<run id>-…`, when
  # the name holds that form exactly once.
  local rest="${1##*/}" id="" n=0
  while [[ "$rest" =~ $RUN_NAME_RE ]]; do
    n=$((n + 1)); id=${BASH_REMATCH[1]}
    # The closing hyphen may open the next one.
    rest="-${rest#*"${BASH_REMATCH[0]}"}"
  done
  [ "$n" = 1 ] || return 1
  printf '%s' "$id"
}

read_state() {
  # read_state <path> <head> <branch ref|-> — four lines: a reason to keep the
  # worktree or `-`, the number of ignored entries, a few of their names, and
  # the branch name its upstream has on the remote or `-`.
  local top out why=- n=0 names=- up=- rc=0
  top=$(git_read "$1" rev-parse --show-toplevel) || top=""
  # A folder whose `.git` is gone would answer for a repository above it.
  if [ -z "$top" ] || ! [ "$top" -ef "$1" ]; then
    printf '작업 트리 상태를 읽지 못함\n0\n-\n-\n'; return 0
  fi
  out=$(git_read "$1" status --porcelain --untracked-files=normal --ignored) || rc=$?
  if [ "$rc" != 0 ]; then
    printf '작업 트리 상태를 읽지 못함(git 종료 %s)\n0\n-\n-\n' "$rc"; return 0
  fi
  if [ -n "$out" ]; then
    why=$(printf '%s\n' "$out" | cawk '
      substr($0, 1, 3) != "!! " { n++; if (n <= 3) s = s (n > 1 ? ", " : "") substr($0, 4) }
      END { if (n) printf "커밋되지 않은 변경 %d건(%s%s)", n, s, (n > 3 ? " 등" : ""); else printf "-" }')
    n=$(printf '%s\n' "$out" | cawk 'substr($0, 1, 3) == "!! " { n++ } END { print n + 0 }')
    names=$(printf '%s\n' "$out" | cawk '
      substr($0, 1, 3) == "!! " { n++; if (n <= 3) s = s (n > 1 ? ", " : "") substr($0, 4) }
      END { printf "%s%s", (n ? s : "-"), (n > 3 ? " 등" : "") }')
  fi
  if [ "$why" = - ] && [ "$3" = - ]; then
    out=$(git_read "$1" for-each-ref --count=1 --contains "$2" refs/heads refs/remotes refs/cc-review) || rc=$?
    if [ "$rc" != 0 ]; then why="분리된 HEAD 의 커밋을 확인하지 못함(git 종료 ${rc})"
    elif [ -z "$out" ]; then why='분리된 HEAD 의 커밋이 어느 ref 에도 없음'; fi
  elif [ "$3" != - ]; then
    up=$(git_read "$1" for-each-ref '--format=%(upstream:remoteref)' "$3") || up=""
    up=${up#refs/heads/}
  fi
  printf '%s\n%s\n%s\n%s\n' "$why" "$n" "$names" "${up:--}"
}

repo_slug() {
  # repo_slug <main worktree> — `owner/name` when `origin` is on github.com.
  local url host path
  url=$(git_read "$1" config --get remote.origin.url) || return 1
  url=${url%/}; url=${url%.git}
  case "$url" in
    *://*/*) url=${url#*://}; host=${url%%/*}; path=${url#*/}; host=${host##*@}; host=${host%%:*} ;;
    *:*) host=${url%%:*}; path=${url#*:}; path=${path#/}; host=${host##*@} ;;
    *) return 1 ;;
  esac
  [ "$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')" = github.com ] || return 1
  [[ "$path" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || return 1
  printf '%s' "$path"
}

read_prs() {
  # read_prs <main worktree> <out> — the repository's open pull requests: `ok`
  # and one "<branch><TAB><head>" line each, or one line with why they cannot be
  # known. Not knowing is never read as having none.
  local slug rc=0 n
  slug=$(repo_slug "$1") || { printf 'GitHub 원격이 없음\n' > "$2"; return 0; }
  GH_PROMPT_DISABLED=1 GH_HOST=github.com "${CC_REMOTE_GH:-gh}" pr list -R "$slug" --state open \
    --limit "$PR_LIMIT" --json headRefName,headRefOid > "$2.json" 2>/dev/null </dev/null || rc=$?
  if [ "$rc" != 0 ]; then printf 'gh 종료 %s\n' "$rc" > "$2"; return 0; fi
  if ! jq -r 'if type == "array" then .[] | [.headRefName, .headRefOid] | @tsv else error("shape") end' \
       "$2.json" > "$2.rows" 2>/dev/null; then
    printf 'gh 출력을 읽지 못함\n' > "$2"; return 0
  fi
  n=$(grep -c . "$2.rows")
  if [ "$n" -ge "$PR_LIMIT" ]; then printf '열린 PR 이 조회 상한 %s개에 닿음\n' "$PR_LIMIT" > "$2"; return 0; fi
  { printf 'ok\n'; cat "$2.rows"; } > "$2"
}

judge_worktree() {
  # judge_worktree <run id> <path> <main> <head> <branch|-> <locked> <basis>
  # <basis note> <pr file> <state file> — may this worktree be removed. 0 with the
  # basis in J_WHY, or 1 with the first reason that keeps it. An empty <basis>
  # is a run that is not over, and its worktree is not opened. A <state file>
  # that does not exist is filled here.
  local id="$1" p="$2" main="$3" head="$4" branch="$5" real owner first why n names up
  J_WHY=""
  if [ ! -d "$p" ]; then J_WHY='폴더 없음(등록만 남음)'; return 1; fi
  real=$(cd "$p" 2>/dev/null && pwd -P) || { J_WHY='폴더를 열지 못함'; return 1; }
  if [ "$p" -ef "$main" ]; then J_WHY='메인 워크트리'; return 1; fi
  case "$START_DIR/" in "$real"/*) J_WHY='현재 디렉터리가 이 안에 있음'; return 1 ;; esac
  if [ "$6" != 0 ]; then J_WHY='잠김'; return 1; fi

  if [ -z "$7" ]; then J_WHY="$8"; return 1; fi

  owner=$(ID="$id" A="$p" B="$real" cawk -F'\t' '
    $1 != ENVIRON["ID"] && ($2 == ENVIRON["A"] || $2 == ENVIRON["B"]) { print $1; exit }' "$T/claims")
  if [ -n "$owner" ]; then J_WHY="다른 열린 런 ${owner} 의 원장이 이 경로를 씀"; return 1; fi

  [ -s "${10}" ] || read_state "$p" "$head" "$branch" > "${10}"
  { IFS= read -r why; IFS= read -r n; IFS= read -r names; IFS= read -r up; } < "${10}"
  if [ "$why" != - ]; then J_WHY="$why"; return 1; fi

  IFS= read -r first < "$9" || first='PR 목록 없음'
  if [ "$first" != ok ]; then J_WHY="PR 확인 불가(${first})"; return 1; fi
  if B="${branch#refs/heads/}" U="$up" H="$head" cawk -F'\t' '
       NR > 1 && (($1 != "-" && ($1 == ENVIRON["B"] || $1 == ENVIRON["U"])) || $2 == ENVIRON["H"]) { f = 1; exit }
       END { exit f ? 0 : 1 }' "$9"; then
    J_WHY='열린 PR 있음'; return 1
  fi

  J_WHY="$8"
  [ "$n" = 0 ] || J_WHY="$J_WHY · 함께 지워질 무시된 항목 ${n}개(${names})"
  return 0
}

# --------------------------------------------------------------------------
# list
# --------------------------------------------------------------------------

add_docs_dir() {
  # add_docs_dir <ledger or manifest path> — remembers its `docs/pipeline-run`.
  local d
  case "$1" in /*/docs/pipeline-run/*) d=${1%/*} ;; *) return 0 ;; esac
  grep -qxF -- "$d" "$T/docs.named" && return 0
  printf '%s\n' "$d" >> "$T/docs.named"
  if ! d=$(cd "$d" 2>/dev/null && pwd -P); then
    printf -- '- %s — 원장 디렉터리가 없음\n' "${1%/*}" >> "$T/repos.lost"
    return 0
  fi
  grep -qxF -- "$d" "$T/docs" || printf '%s\n' "$d" >> "$T/docs"
}

discover_repos() {
  # discover_repos — the repositories the manifests of $T/docs name and that are
  # not known yet: their worktrees into $T/wt, their pull requests in the
  # background.
  local d m real common rc
  while IFS= read -r d; do
    grep -qxF -- "$d" "$T/docs.read" && continue
    printf '%s\n' "$d" >> "$T/docs.read"
    find "$d" -maxdepth 1 -type f -name '*.plan.md' -exec awk '
      index($0, "- `target` | ") == 1 {
        n = split($0, f, / \| /); k = "메인 워크트리="
        for (i = 2; i <= n; i++) if (index(f[i], k) == 1) print substr(f[i], length(k) + 1)
      }' {} + 2>/dev/null
  done < "$T/docs" | cawk 'NF && !seen[$0]++' > "$T/mains.found"
  while IFS= read -r m; do
    grep -qxF -- "$m" "$T/mains.named" && continue
    printf '%s\n' "$m" >> "$T/mains.named"
    case "$m" in /*) ;; *) continue ;; esac
    if [ ! -d "$m" ]; then printf -- '- %s — 폴더가 없음\n' "$m" >> "$T/repos.lost"; continue; fi
    real=$(cd "$m" 2>/dev/null && pwd -P) && common=$(git_read "$m" rev-parse --git-common-dir) \
      && common=$(cd "$real" && cd "$common" 2>/dev/null && pwd -P) \
      || { printf -- '- %s — git 레포로 읽지 못함\n' "$m" >> "$T/repos.lost"; continue; }
    grep -qxF -- "$common" "$T/commons" && continue
    printf '%s\n' "$common" >> "$T/commons"
    rc=0; worktree_records "$real" "$T/records" "$T/odd" || rc=$?
    if [ "$rc" != 0 ]; then printf -- '- %s — 워크트리 목록을 읽지 못함\n' "$m" >> "$T/repos.lost"; continue; fi
    REPOS=$((REPOS + 1))
    add_worktrees "$REPOS"
    read_prs "$real" "$T/pr.$REPOS" &
    PR_PIDS="$PR_PIDS $!"
  done < "$T/mains.found"
}

add_worktrees() {
  # add_worktrees <repository number> — $T/records into $T/wt as
  # "<n> <run id> <path> <main> <head> <branch> <locked> <repository number>".
  local p head branch lock main="" id
  while IFS="$TAB" read -r p head branch lock; do
    [ -n "$main" ] || main=$p
    if id=$(name_run_id "$p"); then
      WTS=$((WTS + 1))
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$WTS" "$id" "$p" "$main" "$head" "$branch" "$lock" "$1" >> "$T/wt"
    elif [[ "${p##*/}" =~ $RUN_ID_RE ]]; then
      printf -- '- %s\n' "$p" >> "$T/wt.others"
    fi
  done < "$T/records"
}

find_ledger() {
  # find_ledger <run id> — the first collected ledger of that run with a `run` row.
  local d
  while IFS= read -r d; do
    if has_run_row "$d/$1.md"; then printf '%s' "$d/$1.md"; return 0; fi
  done < "$T/docs"
  return 1
}

read_states() {
  # read_states <list of $T/wt lines> — their states, by STATE_WORKERS workers.
  local k=0 pids="" pid
  [ -s "$1" ] || return 0
  while [ "$k" -lt "$STATE_WORKERS" ]; do
    cawk -v k="$k" -v n="$STATE_WORKERS" 'NR % n == k' "$1" > "$1.$k"
    state_worker "$1.$k" &
    pids="$pids $!"
    k=$((k + 1))
  done
  for pid in $pids; do wait "$pid"; done
}

state_worker() {
  local n id p main head branch lock repo
  while IFS="$TAB" read -r n id p main head branch lock repo; do
    [ ! -d "$p" ] || read_state "$p" "$head" "$branch" > "$T/state/$n"
  done < "$1"
}

idle_text() {
  is_number "$1" || { printf '%s' "$1"; return 0; }
  if [ "$1" -ge 86400 ]; then printf '%s일 %s시간' "$(($1 / 86400))" "$(($1 % 86400 / 3600))"
  else printf '%s시간 %s분' "$(($1 / 3600))" "$(($1 % 3600 / 60))"; fi
}

deadline_text() { if is_number "$1"; then cc_epoch_to_iso "$1"; else printf '없음'; fi; }

no_deadline_why() {
  # no_deadline_why <manifest|-> — why the census has no deadline for the run.
  local dl=""
  [ "$1" != - ] || { printf '매니페스트를 찾지 못함'; return 0; }
  cc__manifest_deadline_into dl "$1"
  case "$dl" in
    '') printf '매니페스트에 벽시계 마감이 없음' ;;
    없음|'(없음)') printf '벽시계 마감이 없음으로 정해진 런' ;;
    *) printf '마감 기록을 읽지 못함' ;;
  esac
}

classify_runs() {
  # classify_runs — each census row into the sections of the list, and
  # "<run id> <적용|후보|-> <way>" into $T/dest for the runs that can be closed.
  local id live basis idle dl verdict ledger manifest dir way dest note line
  : > "$T/dest"; : > "$T/runs.apply"; : > "$T/runs.cand"; : > "$T/sec.lost"; : > "$T/sec.noverb"; : > "$T/sec.nodl"
  while IFS="$TAB" read -r id live basis idle dl verdict ledger manifest dir; do
    [ "$id" != 'cc-fleet-census v1' ] || continue
    way=$(close_way "$dir" "$verdict"); dest=- note='닫지 않음'
    case "$verdict" in
      닫음|승인대기|정지기록대기|판독불가)
        if ! is_run_id "$id"; then note='닫지 않음(이름이 런 id 형식이 아님)'
        elif ! is_number "$dl"; then note='닫지 않음(유효 마감을 읽을 수 없음)'
        elif [ "$dl" -ge "$NOW" ]; then note='닫지 않음(마감이 지나지 않음)'
        elif [ "$verdict" = 닫음 ] && [ "$way" = 동사 ]; then dest=적용 note='적용 파일에 있음'
        else dest=후보 note='후보 파일에 있음'; fi ;;
    esac
    line="- $id · 판정 $verdict · 판별 $live · 근거 $basis · 유휴 $(idle_text "$idle") · 마감 $(deadline_text "$dl")"
    printf '%s · %s\n' "$line" "$note" >> "$T/sec.$verdict"
    if [ "$verdict" = 판독불가 ] && { [ "$ledger" = - ] || [ "$manifest" = - ]; }; then
      if [ "$ledger" != - ]; then note='매니페스트 없음'
      elif [ "$manifest" != - ]; then note='원장 없음'
      else note='원장과 매니페스트 없음'; fi
      printf -- '- %s · %s · %s\n' "$id" "$note" "$dir" >> "$T/sec.lost"
    fi
    if pinned_without_verb "$dir"; then
      printf -- '- %s · 판정 %s\n' "$id" "$verdict" >> "$T/sec.noverb"
    fi
    if [ "$verdict" != 종단 ] && ! is_number "$dl"; then
      printf -- '- %s · %s\n' "$id" "$(no_deadline_why "$manifest")" >> "$T/sec.nodl"
    fi
    [ "$dest" != - ] || continue
    printf '%s\t%s\n' "$id" "$dest" >> "$T/dest"
    line=$(printf '런\t%s\t%s\t%s\t%s\t%s\t%s' "$id" "$verdict" "$dl" "$dir" "$ledger" "$manifest")
    if [ "$dest" = 적용 ]; then printf '%s\n' "$line" >> "$T/runs.apply"
    else printf '%s\n' "$line" >> "$T/runs.cand"; fi
  done < "$T/census"
}

run_facts() {
  # run_facts <run id> — B_KIND, B_NOTE, B_DEST and the ledger and the manifest of
  # a worktree's run. The worktrees come sorted by run, so one is remembered.
  [ "$1" != "$B_FOR" ] || return 0
  local line="" verdict=""
  B_FOR=$1 B_DEST=- B_LEDGER=- B_MANIFEST=-
  if census_row "$1"; then
    verdict=$C_VERDICT B_LEDGER=$C_LEDGER B_MANIFEST=$C_MANIFEST
  else
    if [ -r "$ROOT/$1/ledger-path" ]; then IFS= read -r line < "$ROOT/$1/ledger-path" || :; fi
    case "$line" in
      *"$TAB"*) ;;
      /*/"$1.md") [ ! -r "$line" ] || B_LEDGER=$line ;;
    esac
    [ "$B_LEDGER" != - ] || B_LEDGER=$(find_ledger "$1") || B_LEDGER=-
    [ "$B_LEDGER" = - ] || [ ! -r "${B_LEDGER%.md}.plan.md" ] || B_MANIFEST=${B_LEDGER%.md}.plan.md
  fi
  terminal_basis "$1" "$verdict" "$B_LEDGER" && return 0
  B_DEST=$(K="$1" cawk -F'\t' '$1 == ENVIRON["K"] { print $2; exit }' "$T/dest")
  if [ -n "$B_DEST" ]; then B_KIND=닫은뒤 B_NOTE='런을 닫은 뒤'; else B_DEST=-; fi
}

judge_all_worktrees() {
  # judge_all_worktrees — every line of $T/wt.sorted into the list and the files.
  local n id p main head branch lock repo line
  : > "$T/wt.apply"; : > "$T/wt.cand"; : > "$T/sec.free"; : > "$T/sec.after"; : > "$T/sec.keep"
  while IFS="$TAB" read -r n id p main head branch lock repo; do
    run_facts "$id"
    if ! judge_worktree "$id" "$p" "$main" "$head" "$branch" "$lock" "$B_KIND" "$B_NOTE" \
         "$T/pr.$repo" "$T/state/$n"; then
      printf -- '- %s · 런 %s · %s\n' "$p" "$id" "$J_WHY" >> "$T/sec.keep"
      continue
    fi
    line=$(printf '워크트리\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "$id" "$B_KIND" "$p" "$main" "$head" "$branch" \
      "$B_LEDGER" "$B_MANIFEST")
    if [ "$B_KIND" != 닫은뒤 ]; then
      printf -- '- %s · 런 %s · %s\n' "$p" "$id" "$J_WHY" >> "$T/sec.free"
      printf '%s\n' "$line" >> "$T/wt.apply"
    else
      printf -- '- %s · 런 %s · %s · %s 파일에 있음\n' "$p" "$id" "$J_WHY" "$B_DEST" >> "$T/sec.after"
      if [ "$B_DEST" = 적용 ]; then printf '%s\n' "$line" >> "$T/wt.apply"
      else printf '%s\n' "$line" >> "$T/wt.cand"; fi
    fi
  done < "$T/wt.sorted"
  while IFS= read -r p; do
    printf -- '- %s · 경로에 탭이나 줄바꿈이 있어 적용 파일에 적을 수 없음\n' "$p" >> "$T/sec.keep"
  done < "$T/odd"
}

count() { if [ -f "$1" ]; then cawk 'END { print NR }' "$1"; else printf '0\n'; fi; }

section() {
  # section <title> <file> — a heading with the number of lines, and the lines.
  printf '\n## %s (%s)\n' "$1" "$(count "$2")"
  if [ -s "$2" ]; then cat "$2"; else printf '없음\n'; fi
}

print_list() {
  local v
  printf '# 쌓인 런과 워크트리 정리 목록\n\n'
  printf '만든 시각: %s\nrun root: %s\n' "$(cc_epoch_to_iso "$NOW")" "$ROOT"
  for v in 닫음 승인대기 정지기록대기 판독불가 살아있음 마감전 종단; do
    section "판정 $v" "$T/sec.$v"
  done
  section '원장이나 매니페스트를 찾지 못한 판독불가 런과 런 디렉터리' "$T/sec.lost"
  section '고정 사본이 닫는 동사를 모르는 런' "$T/sec.noverb"
  section '유효 마감을 읽을 수 없어 표시해도 닫지 않는 런' "$T/sec.nodl"
  section '지울 수 있는 워크트리' "$T/sec.free"
  section '런을 닫은 뒤 지울 수 있는 워크트리' "$T/sec.after"
  section '남기는 워크트리와 이유' "$T/sec.keep"
  section '이름에 런 id 가 있지만 파이프라인 이름 형식이 아니어서 다루지 않는 워크트리' "$T/wt.others"
  printf '\n## 보존 회수\n'
  printf '닫힌 런의 런 디렉터리는 기존 보존 회수가 마지막 게이트 진입 30일 뒤 지운다.\n'
  printf '런 범위 blocked 행이 풀리지 않은 채 닫힌 런은 정산 멈춤일 때만 회수된다.\n'
  printf '\n## 적용하는 방법\n'
  printf '1. apply.tsv 에서 처리하지 않을 줄을 지운다.\n'
  printf '2. 더 처리할 런과 워크트리는 candidates.tsv 의 줄을 고치지 않고 그대로 apply.tsv 에 옮긴다.\n'
  printf '3. 파이프라인 밖의 셸에서 실행한다: bash %q apply %q\n' "$tool_dir/stale-run-cleanup.sh" "$OUT/apply.tsv"
  printf '판정이 목록과 달라진 런은 닫지 않는다. 판독불가 런과 닫는 동사를 모르는 런은 원장 기록 없이 done 한 줄로 닫힌다.\n'
  printf '무시된 항목은 워크트리와 함께 지워지고 되찾을 수 없다. 브랜치는 남는다.\n'
  printf '\n## 찾지 못하는 범위\n'
  printf '레포는 런 디렉터리의 기록이 가리키는 원장 디렉터리와 그 안의 매니페스트로 찾는다. 모든 런 디렉터리가 이미 회수된 레포는 찾지 못한다.\n'
  section '사라졌거나 읽지 못한 레포와 원장 디렉터리' "$T/repos.lost"
}

print_tsv() {
  # print_tsv <file of lines>... — the lines under the apply file's header.
  printf '%s\t%s\t%s\n' "$APPLY_HEADER" "$NOW" "$ROOT"
  cat "$@"
}

place_file() {
  # place_file <name> — stdin into the result directory, whole or not at all.
  cat > "$OUT/.$1.$$" && mv -f "$OUT/.$1.$$" "$OUT/$1" && return 0
  rm -f "$OUT/.$1.$$"
  fail "결과 파일을 쓰지 못했습니다 — $OUT/$1"
}

cmd_list() {
  local root="$STATE_ROOT/run" made=0 census_pid entry name line pid rc=0 v
  local n id p main head branch lock repo
  OUT="" NOW=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --out) [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error "--out 에 값이 없습니다"; OUT=$2; shift 2 ;;
      --run-root) [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error "--run-root 에 값이 없습니다"; root=$2; shift 2 ;;
      --now)
        [ "$#" -ge 2 ] || usage_error "--now 에 값이 없습니다"
        is_number "$2" || usage_error "--now 가 10진 정수가 아닙니다 — $2"
        NOW=$((10#$2)); shift 2 ;;
      *) usage_error "알 수 없는 인자입니다 — $1" ;;
    esac
  done
  ROOT=$(cd -- "$root" 2>/dev/null && pwd) || fail "run root 를 읽을 수 없습니다"
  [ -n "$NOW" ] || NOW=$(date -u +%s)
  umask 077
  if [ -z "$OUT" ]; then
    OUT="$STATE_ROOT/stale-run-cleanup/$(utc_stamp)"
    [ ! -e "$OUT" ] || OUT="$OUT-$$"
  fi
  [ -d "$OUT" ] || made=1
  mkdir -p -- "$OUT" 2>/dev/null && OUT=$(cd -- "$OUT" && pwd) && [ -w "$OUT" ] \
    || fail "결과 디렉터리를 만들지 못했습니다"

  make_scratch
  mkdir "$T/state"
  for v in docs docs.named docs.read mains.named commons repos.lost odd wt wt.others; do : > "$T/$v"; done
  REPOS=0 WTS=0 PR_PIDS="" B_FOR=""

  bash "$tool_dir/fleet-census.sh" --run-root "$ROOT" --now "$NOW" > "$T/census" 2>/dev/null </dev/null &
  census_pid=$!

  # What does not wait for the census: the repositories the run directories
  # name, and the worktrees of runs that are over whatever it says.
  for entry in "$ROOT"/*; do
    [ -r "$entry/ledger-path" ] || continue
    line=""; IFS= read -r line < "$entry/ledger-path" || :
    [ "${line##*/}" != "${entry##*/}.md" ] || add_docs_dir "$line"
  done
  discover_repos
  while IFS="$TAB" read -r n id p main head branch lock repo; do
    if [ -s "$ROOT/$id/done" ] || { [ ! -e "$ROOT/$id" ] && find_ledger "$id" > /dev/null; }; then
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "$id" "$p" "$main" "$head" "$branch" "$lock" "$repo"
    fi
  done < "$T/wt" > "$T/first"
  read_states "$T/first"

  wait "$census_pid" || rc=$?
  if [ "$rc" != 0 ] || ! census_ok "$T/census"; then
    for pid in $PR_PIDS; do wait "$pid"; done
    [ "$made" = 0 ] || rmdir "$OUT" 2>/dev/null
    fail "호스트 런 인구 조사에 실패했습니다(종료 ${rc})"
  fi
  while IFS="$TAB" read -r name v v v v v line entry v; do
    [ "$name" != 'cc-fleet-census v1' ] || continue
    add_docs_dir "$line"; add_docs_dir "$entry"
  done < "$T/census"
  discover_repos
  collect_claims
  classify_runs
  LC_ALL=C sort -t "$TAB" -k2,2 -k3,3 "$T/wt" > "$T/wt.sorted"
  while IFS="$TAB" read -r n id p main head branch lock repo; do
    [ ! -s "$T/state/$n" ] || continue
    run_facts "$id"
    [ -z "$B_KIND" ] || printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "$id" "$p" "$main" "$head" "$branch" "$lock" "$repo"
  done < "$T/wt.sorted" > "$T/second"
  read_states "$T/second"
  for pid in $PR_PIDS; do wait "$pid"; done
  judge_all_worktrees

  print_list > "$T/list.txt"
  place_file list.txt < "$T/list.txt"
  print_tsv "$T/runs.apply" "$T/wt.apply" > "$T/apply.tsv"
  place_file apply.tsv < "$T/apply.tsv"
  print_tsv "$T/runs.cand" "$T/wt.cand" > "$T/candidates.tsv"
  place_file candidates.tsv < "$T/candidates.tsv"

  line=""
  for v in 닫음 승인대기 정지기록대기 판독불가 살아있음 마감전 종단; do
    line="$line${line:+ · }$v $(count "$T/sec.$v")"
  done
  printf '런: %s\n' "$line"
  printf '워크트리: 지울 수 있음 %s · 닫힌 뒤 지울 수 있음 %s · 남김 %s\n' \
    "$(count "$T/sec.free")" "$(count "$T/sec.after")" "$(count "$T/sec.keep")"
  printf '목록: %s\n적용 파일: %s\n후보 파일: %s\n' "$OUT/list.txt" "$OUT/apply.tsv" "$OUT/candidates.tsv"
}

# --------------------------------------------------------------------------
# apply
# --------------------------------------------------------------------------

check_apply_file() {
  # check_apply_file <file> — prints the first thing wrong with it, or nothing.
  ROOT="$ROOT" HEADER="$APPLY_HEADER" cawk -F'\t' '
    function no(why) { printf "%d번째 줄: %s\n", NR, why; bad = 1; exit }
    function num(s) { return s ~ /^[0-9]+$/ }
    function hex(s) { return s ~ /^[0123456789abcdef]+$/ }
    function runid(s) {
      return length(s) == 17 && num(substr(s, 1, 8)) && substr(s, 9, 1) == "-" && hex(substr(s, 10))
    }
    function path(s) { return substr(s, 1, 1) == "/" }
    function opt(s) { return s == "-" || path(s) }
    $0 == "" || substr($0, 1, 1) == "#" { next }
    !head {
      if ($1 != ENVIRON["HEADER"] || NF != 3 || !num($2)) no("머리줄이 " ENVIRON["HEADER"] " 형식이 아님")
      if ($3 != ENVIRON["ROOT"]) no("run root 가 이 환경의 것과 다름")
      head = 1; next
    }
    $1 == "런" {
      if (NF != 7) no("필드 수가 다름")
      if (!runid($2)) no("런 id 형식이 아님")
      if ($3 !~ /^(종단|판독불가|마감전|살아있음|승인대기|정지기록대기|닫음)$/) no("모르는 종결 판정")
      if ($4 != "-" && !num($4)) no("유효 마감이 숫자가 아님")
      if ($5 != ENVIRON["ROOT"] "/" $2) no("런 디렉터리가 run root 아래의 것이 아님")
      if (!opt($6) || !opt($7)) no("절대 경로가 아님")
      if (run[$2]++) no("같은 런이 두 번 나옴")
      next
    }
    $1 == "워크트리" {
      if (NF != 9) no("필드 수가 다름")
      if (!runid($2)) no("런 id 형식이 아님")
      if ($3 !~ /^(done|종단판정|회수|닫은뒤)$/) no("모르는 종단 근거")
      if (!path($4) || !path($5) || !opt($8) || !opt($9)) no("절대 경로가 아님")
      if (!hex($6) || (length($6) != 40 && length($6) != 64)) no("HEAD 가 커밋 sha 가 아님")
      if ($7 != "-" && index($7, "refs/heads/") != 1) no("브랜치 ref 형식이 아님")
      if (wt[$4]++) no("같은 워크트리가 두 번 나옴")
      next
    }
    { no("런 줄도 워크트리 줄도 아님") }
    END { if (!bad && !head) print "머리줄이 없음" }' "$1"
}

report() {
  # report <런|워크트리> <run id> <path> <result> <detail> — one line to stdout and
  # to the result file, as it happens.
  printf '%s\t%s\t%s\t%s\t%s\n' "$@"
  printf '%s\t%s\t%s\t%s\t%s\n' "$@" >> "$RESULT" || APPLY_RC=1
  [ "$4" != 실패 ] || APPLY_RC=1
}

manifest_home() {
  # manifest_home <manifest> — the header's `origin-worktree=`, read the way the
  # gate reads it; empty when the header has none.
  LC_ALL=C sed -n '2,8p' "$1" 2>/dev/null | LC_ALL=C tr '\n' ' ' \
    | LC_ALL=C sed -n 's/.*[; ]origin-worktree=\([^;]*\).*/\1/p' | LC_ALL=C sed 's/[[:space:]]*$//'
}

close_by_verb() {
  # close_by_verb <run id> <run dir> <manifest> — the gate refuses a directory
  # outside the run's repositories, and it updates the main worktree when it ends
  # a run: it is called from the run's own worktree and with the caller's umask.
  # Without that worktree in the header the gate takes the current directory for
  # the run's repository, so the call stays there: it closes the run only when
  # `apply` was started in that repository. A relative state home is resolved
  # before the directory changes.
  local first="" home rc=0
  IFS= read -r first < "$3" || :
  if [ "$first" != "# 파이프라인 런 매니페스트 — $1" ]; then
    report 런 "$1" "$2" 건너뜀 '매니페스트 머리의 런 id 가 다름'; return 0
  fi
  home=$(manifest_home "$3")
  if [ -n "$home" ] && ! ( cd -- "$home" ) 2>/dev/null; then
    report 런 "$1" "$2" 실패 '매니페스트의 origin-worktree 로 옮기지 못함'; return 0
  fi
  ( umask "$CALLER_UMASK"
    [ -z "${XDG_STATE_HOME:-}" ] || export XDG_STATE_HOME="${ROOT%/cc-cmds/run}"
    [ -z "$home" ] || cd -- "$home" || exit 1
    exec bash "$GATE" end-abandoned --manifest "$3" --cause 포기 ) >&2 </dev/null || rc=$?
  if [ "$rc" = 0 ] && [ -s "$2/done" ]; then report 런 "$1" "$2" 닫힘 '게이트 동사'
  elif [ "$rc" = 0 ]; then report 런 "$1" "$2" 실패 '게이트는 종료 0 이지만 done 이 없음'
  else report 런 "$1" "$2" 실패 "게이트 종료 ${rc}"; fi
}

close_by_line() {
  # close_by_line <run id> <run dir> <liveness> <deadline|-> — the `done` line the
  # gate writes when a boundary ends a run, placed by hard link so that whoever
  # wrote first wins. The ledger is not written.
  local now
  now=$(date -u +%s)
  case "$3" in
    스테이지|직접작업|할당량대기|CI대기) report 런 "$1" "$2" 건너뜀 "살아 있음($3)"; return 0 ;;
  esac
  if ! is_number "$4"; then report 런 "$1" "$2" 건너뜀 '유효 마감을 읽을 수 없음'; return 0; fi
  if [ "$4" -ge "$now" ]; then report 런 "$1" "$2" 건너뜀 '마감이 지나지 않음'; return 0; fi
  if ! DONE_TMP=$(mktemp "$2/done.XXXXXX" 2>/dev/null); then
    DONE_TMP=""; report 런 "$1" "$2" 실패 '런 디렉터리에 쓰지 못함'; return 0
  fi
  if ! printf '%s 종단 — 경계 포기 · 근거 사람이 정리 목록에서 이 런을 포기했다\n' \
       "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$DONE_TMP"; then
    report 런 "$1" "$2" 실패 '런 디렉터리에 쓰지 못함'
  elif ln "$DONE_TMP" "$2/done" 2>/dev/null; then
    report 런 "$1" "$2" 닫힘 'done 한 줄'
  elif [ -s "$2/done" ]; then
    report 런 "$1" "$2" 건너뜀 '먼저 닫힘'
  else
    report 런 "$1" "$2" 실패 'done 을 만들지 못함'
  fi
  rm -f "$DONE_TMP"; DONE_TMP=""
}

apply_run() {
  # apply_run <run id> <verdict> <deadline> <run dir> <ledger|-> <manifest|->
  local id="$1" dir="$4" now_verdict
  if ! census_row "$id"; then
    if [ -s "$dir/done" ]; then report 런 "$id" "$dir" 건너뜀 '이미 닫힘'
    else report 런 "$id" "$dir" 건너뜀 '열린 런이 아님'; fi
    return 0
  fi
  if [ "$C_LEDGER" != "$5" ] || [ "$C_MANIFEST" != "$6" ]; then
    report 런 "$id" "$dir" 건너뜀 '원장이나 매니페스트 경로가 목록과 다름'; return 0
  fi
  now_verdict=$(cc_run_close_verdict "$dir" "$(unless_dash "$5")" "$(unless_dash "$6")") || now_verdict=""
  case "$now_verdict" in
    닫음|승인대기|정지기록대기|판독불가) ;;
    *) report 런 "$id" "$dir" 건너뜀 "닫지 않는 판정(${now_verdict:-읽지 못함})"; return 0 ;;
  esac
  if [ "$now_verdict" != "$2" ]; then
    report 런 "$id" "$dir" 건너뜀 "판정이 바뀜(목록 $2, 지금 ${now_verdict})"; return 0
  fi
  if [ "$(close_way "$dir" "$now_verdict")" = 동사 ]; then close_by_verb "$id" "$dir" "$6"
  else close_by_line "$id" "$dir" "$C_LIVE" "$C_DEADLINE"; fi
}

repo_prs_into() {
  # repo_prs_into <var> <main> — the file with that repository's open pull
  # requests, read once per execution.
  local i=1
  while [ "$i" -le "$REPOS" ]; do
    if [ "${REPO_MAINS[$i]}" = "$2" ]; then printf -v "$1" '%s' "$T/pr.$i"; return 0; fi
    i=$((i + 1))
  done
  REPOS=$i
  REPO_MAINS[$i]=$2
  read_prs "$2" "$T/pr.$i"
  printf -v "$1" '%s' "$T/pr.$i"
}

apply_worktree() {
  # apply_worktree <run id> <path> <main> <head> <branch|-> <ledger|->
  local id="$1" p="$2" main="$3" now_main="" head="" branch="" lock="" verdict="" prs rc=0
  if [ ! -d "$p" ]; then report 워크트리 "$id" "$p" 건너뜀 '폴더 없음'; return 0; fi
  if [ "$(name_run_id "$p")" != "$id" ]; then
    report 워크트리 "$id" "$p" 건너뜀 '폴더 이름의 런 id 가 줄과 다름'; return 0
  fi
  if ! [ -d "$main" ] || ! worktree_records "$main" "$T/records" "$T/odd"; then
    report 워크트리 "$id" "$p" 건너뜀 '레포의 워크트리 목록을 읽지 못함'; return 0
  fi
  IFS="$TAB" read -r now_main head < "$T/records"
  head=""
  IFS="$TAB" read -r head branch lock <<EOF
$(P="$p" cawk -F'\t' '$1 == ENVIRON["P"] { print $2 "\t" $3 "\t" $4; exit }' "$T/records")
EOF
  if [ "$now_main" != "$main" ] || [ -z "$head" ]; then
    report 워크트리 "$id" "$p" 건너뜀 '이 레포에 등록된 워크트리가 아님'; return 0
  fi
  if [ "$head" != "$4" ] || [ "$branch" != "$5" ]; then
    report 워크트리 "$id" "$p" 건너뜀 'HEAD 나 브랜치가 목록과 다름'; return 0
  fi
  if census_row "$id" && [ ! -s "$ROOT/$id/done" ]; then
    verdict=$(cc_run_close_verdict "$C_DIR" "$(unless_dash "$C_LEDGER")" "$(unless_dash "$C_MANIFEST")") || verdict=""
  fi
  terminal_basis "$id" "$verdict" "$6" || :
  repo_prs_into prs "$main"
  rm -f "$T/state.now"
  if ! judge_worktree "$id" "$p" "$main" "$head" "$branch" "$lock" "$B_KIND" "$B_NOTE" "$prs" "$T/state.now"; then
    report 워크트리 "$id" "$p" 건너뜀 "$J_WHY"; return 0
  fi
  ( cd "$main" && git worktree remove "$p" ) > /dev/null 2>&1 </dev/null || rc=$?
  if [ "$rc" = 0 ]; then report 워크트리 "$id" "$p" 지움 "$J_WHY"
  else report 워크트리 "$id" "$p" 실패 "git 종료 ${rc}"; fi
}

cmd_apply() {
  local file dir why rc=0 kind a b c d e f g h
  if [ -n "${CC_PIPELINE_RUN_ID+x}${CC_PIPELINE_STAGE_ID+x}${CC_PIPELINE_SHIFT_ID+x}" ]; then
    printf 'stale-run-cleanup.sh: apply 는 파이프라인 안에서 돌지 않습니다\n' >&2
    exit 3
  fi
  [ "$#" -eq 1 ] && [ -n "$1" ] || usage_error "apply 는 적용 파일 하나를 받습니다"
  file=$1
  [ -f "$file" ] && [ -r "$file" ] || usage_error "적용 파일을 읽을 수 없습니다 — $file"
  ROOT=$(cd -- "$STATE_ROOT/run" 2>/dev/null && pwd) || fail "run root 를 읽을 수 없습니다"
  umask 077
  make_scratch
  # The lines acted on are the lines checked, also when the file is edited meanwhile.
  cat -- "$file" > "$T/apply" || fail "적용 파일을 읽지 못했습니다"
  why=$(check_apply_file "$T/apply") || why=${why:-검사하지 못함}
  [ -z "$why" ] || usage_error "적용 파일 형식 오류 — $why"

  bash "$tool_dir/fleet-census.sh" --run-root "$ROOT" > "$T/census" 2>/dev/null </dev/null || rc=$?
  if [ "$rc" != 0 ] || ! census_ok "$T/census"; then
    fail "호스트 런 인구 조사에 실패했습니다(종료 ${rc}). 아무것도 바꾸지 않았습니다"
  fi
  dir=$(cd -- "$(dirname -- "$file")" && pwd) || fail "적용 파일의 디렉터리를 읽을 수 없습니다"
  RESULT="$dir/result-$(utc_stamp).tsv"
  : >> "$RESULT" || fail "결과 파일을 쓸 수 없습니다 — $RESULT"

  APPLY_RC=0 REPOS=0 REPO_MAINS=()
  : > "$T/odd"
  while IFS="$TAB" read -r kind a b c d e f <&3 || [ -n "$kind" ]; do
    [ "$kind" != 런 ] || apply_run "$a" "$b" "$c" "$d" "$e" "$f"
    kind=""
  done 3< "$T/apply"
  collect_claims
  while IFS="$TAB" read -r kind a b c d e f g h <&3 || [ -n "$kind" ]; do
    [ "$kind" != 워크트리 ] || apply_worktree "$a" "$c" "$d" "$e" "$f" "$g"
    kind=""
  done 3< "$T/apply"
  printf '결과: %s\n' "$RESULT"
  exit "$APPLY_RC"
}

[ "$#" -gt 0 ] || usage_error "명령이 없습니다"
command=$1; shift
case "$command" in
  list) cmd_list "$@" ;;
  apply) cmd_apply "$@" ;;
  *) usage_error "모르는 명령입니다 — $command" ;;
esac
