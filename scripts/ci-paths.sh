#!/usr/bin/env bash
# The shared reader of scripts/ci-paths.tsv: whether a change runs a workflow
# on a pull request, and which aggregate check names that workflow's verdict.
#
# The workflows no longer carry `on.pull_request.paths`. A path filter that
# skips a whole workflow leaves its check pending forever, which blocks a merge
# once the check is required, so every pull request starts every workflow and
# each workflow's `changes` job asks this script whether its jobs run. The
# aggregate job named in the list then reports one verdict whether they ran or
# were skipped. check-push (the lint list), gate-select (the gate list) and
# the macOS keepset lint (the notify-macos list) read the same list, so a local
# judgement of "CI runs this" and the CI's own run agree.
#
# Usage:
#   bash scripts/ci-paths.sh match <workflow> <base> <head>
#       the paths changed from `git merge-base <base> <head>` to <head>, held to
#       the workflow's patterns in the list of <head>'s own tree. Run inside the
#       repository. Exit 0 a changed path matches, 1 none does, 2 cannot be
#       judged (an unreadable commit, no list in <head>, no pattern for the
#       workflow, or a pattern form this reader does not take).
#   bash scripts/ci-paths.sh context <workflow>
#       the workflow's aggregate check name, from the working tree's list.
#   bash scripts/ci-paths.sh patterns <workflow>
#       the workflow's patterns in list order, from the working tree's list.
#   bash scripts/ci-paths.sh check
#       (a) every aggregate check name is a job of that key and that `name` in
#       its workflow file, (b) notify-macos.yml's push `paths` equal the
#       notify-macos patterns in order, (c) when
#       .github/rulesets/master-required-checks.json exists, its required
#       status check contexts equal the list's names. Needs mikefarah/yq and jq.
#
# `context`, `patterns` and `check` read the tree at CI_PATHS_ROOT, by default
# the repository this script sits in.
#
# Patterns: an exact path, `<prefix>/**` (anything under the prefix), and `*`
# inside one path segment. Any other form — `**` that is not the whole last
# segment, `?`, `[`, a leading `!` — cannot be judged, and a workflow that
# cannot be judged runs.

set -uo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
CI_PATHS_LIST=scripts/ci-paths.tsv

cp_usage() {
  printf 'ci-paths: 사용법 — match <워크플로> <base> <head> / context <워크플로> / patterns <워크플로> / check\n' >&2
  exit 2
}

cp_undecided() {
  printf 'ci-paths: 판정할 수 없습니다 — %s\n' "$1" >&2
  exit 2
}

cp_root() {
  printf '%s\n' "${CI_PATHS_ROOT:-$(cd "$script_dir/.." && pwd)}"
}

# cp_rows <kind> <workflow> < list — the third field of every row of that kind
# and workflow, in order. A row of either kind that is not exactly three fields
# is a broken list.
cp_rows() {
  LC_ALL=C awk -F '\t' -v k="$1" -v w="$2" '
    /^#/ || /^[[:space:]]*$/ { next }
    ($1 == "문맥" || $1 == "경로") && NF != 3 { bad = 1; next }
    $1 == k && $2 == w { print $3 }
    END { exit bad ? 3 : 0 }'
}

# cp_regex <pattern> — the ERE of one pattern, or exit 1 for a form this reader
# does not take.
cp_regex() {
  local g=$1 out='' tail='' i=0 n c
  case "$g" in
    ''|'!'*|*'?'*|*'['*|*']'*) return 1 ;;
  esac
  case "$g" in
    */'**')
      g=${g%'/**'}
      tail='/.*'
      [ -n "$g" ] || return 1
      ;;
  esac
  case "$g" in
    *'**'*) return 1 ;;
  esac
  n=${#g}
  while [ "$i" -lt "$n" ]; do
    c=${g:$i:1}
    case "$c" in
      '*') out="$out[^/]*" ;;
      '.'|'^'|'$'|'('|')'|'{'|'}'|'+'|'|'|"\\") out="$out\\$c" ;;
      *) out="$out$c" ;;
    esac
    i=$((i + 1))
  done
  printf '^%s%s$\n' "$out" "$tail"
}

cp_match() {
  [ "$#" = 3 ] || cp_usage
  local wf=$1 base=$2 head=$3 h mb list pats re p f changed
  h=$(git rev-parse -q --verify "$head^{commit}" 2>/dev/null) || cp_undecided "head 커밋 $head 을 읽지 못했습니다"
  git rev-parse -q --verify "$base^{commit}" >/dev/null 2>&1 || cp_undecided "베이스 커밋 $base 을 읽지 못했습니다"
  list=$(git show "$h:$CI_PATHS_LIST" 2>/dev/null) || cp_undecided "head $h 의 트리에 $CI_PATHS_LIST 이 없습니다"
  pats=$(printf '%s\n' "$list" | cp_rows 경로 "$wf") || cp_undecided "$CI_PATHS_LIST 에 세 칸이 아닌 행이 있습니다"
  [ -n "$pats" ] || cp_undecided "$CI_PATHS_LIST 에 워크플로 $wf 의 경로 행이 없습니다"
  re=""
  while IFS= read -r p; do
    f=$(cp_regex "$p") || cp_undecided "워크플로 $wf 의 패턴 「${p}」 은 받지 않는 꼴입니다"
    re="$re$f"$'\n'
  done <<EOF
$pats
EOF
  mb=$(git merge-base "$base" "$h" 2>/dev/null) || cp_undecided "$base 와 $h 의 merge-base 를 찾지 못했습니다"
  changed=$(git -c core.quotepath=off diff --no-renames --name-only "$mb" "$h" 2>/dev/null) || cp_undecided "바뀐 경로를 읽지 못했습니다"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      if [[ $f =~ $p ]]; then
        printf 'ci-paths: %s 걸림 — %s\n' "$wf" "$f" >&2
        exit 0
      fi
    done <<EOF
$re
EOF
  done <<EOF
$changed
EOF
  printf 'ci-paths: %s 안 걸림 — 바뀐 경로가 목록의 패턴에 맞지 않습니다\n' "$wf" >&2
  exit 1
}

cp_tree_rows() {
  local kind=$1 wf=$2 root out
  root=$(cp_root)
  [ -f "$root/$CI_PATHS_LIST" ] || cp_undecided "$root/$CI_PATHS_LIST 이 없습니다"
  out=$(cp_rows "$kind" "$wf" < "$root/$CI_PATHS_LIST") || cp_undecided "$CI_PATHS_LIST 에 세 칸이 아닌 행이 있습니다"
  [ -n "$out" ] || cp_undecided "$CI_PATHS_LIST 에 워크플로 $wf 의 $kind 행이 없습니다"
  printf '%s\n' "$out"
}

cp_check() {
  local root list fail=0 wf name got want rs
  root=$(cp_root)
  list="$root/$CI_PATHS_LIST"
  [ -f "$list" ] || cp_undecided "$list 이 없습니다"
  # shellcheck source=scripts/_yq-preflight.sh
  . "$script_dir/_yq-preflight.sh"
  yq_preflight || exit 2
  command -v jq >/dev/null 2>&1 || cp_undecided "jq 가 없습니다"

  # (a) Each aggregate check name is a job of that key and that name.
  rs=$(LC_ALL=C awk -F '\t' '$1 == "문맥" && NF == 3 { print $2 "\t" $3 }' "$list")
  [ -n "$rs" ] || { printf 'ci-paths: check 실패 — 목록에 문맥 행이 없습니다\n' >&2; fail=1; }
  while IFS=$'\t' read -r wf name; do
    [ -n "$wf" ] || continue
    if [ ! -f "$root/.github/workflows/$wf.yml" ]; then
      printf 'ci-paths: check 실패 — 워크플로 파일 .github/workflows/%s.yml 이 없습니다\n' "$wf" >&2
      fail=1; continue
    fi
    got=$(K="$name" yq -r '.jobs[strenv(K)].name // ""' "$root/.github/workflows/$wf.yml" 2>/dev/null) || got=""
    if [ "$got" != "$name" ]; then
      printf 'ci-paths: check 실패 — %s.yml 에 잡 키와 이름이 %s 인 잡이 없습니다\n' "$wf" "$name" >&2
      fail=1
    fi
  done <<EOF
$rs
EOF

  # (b) notify-macos.yml's push paths are the list's notify-macos patterns.
  want=$(cp_rows 경로 notify-macos < "$list") || want=""
  got=$(yq -r 'explode(.) | .["on"].push.paths[]' "$root/.github/workflows/notify-macos.yml" 2>/dev/null) || got=""
  if [ -z "$want" ] || [ "$got" != "$want" ]; then
    printf 'ci-paths: check 실패 — notify-macos.yml 의 push paths 가 목록의 notify-macos 패턴과 순서까지 같지 않습니다\n' >&2
    fail=1
  fi

  # (c) The ruleset, when there is one, requires exactly the list's names.
  rs="$root/.github/rulesets/master-required-checks.json"
  if [ -f "$rs" ]; then
    want=$(LC_ALL=C awk -F '\t' '$1 == "문맥" && NF == 3 { print $3 }' "$list" | LC_ALL=C sort -u)
    got=$(jq -r '[.rules[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[]?.context] | .[]' "$rs" 2>/dev/null | LC_ALL=C sort -u) || got=""
    if [ -z "$got" ] || [ "$got" != "$want" ]; then
      printf 'ci-paths: check 실패 — %s 의 필수 문맥이 목록의 집약 체크 이름과 같지 않습니다\n' ".github/rulesets/master-required-checks.json" >&2
      fail=1
    fi
  fi

  if [ "$fail" = 0 ]; then
    printf 'ci-paths: check 통과\n'
    return 0
  fi
  return 1
}

case "${1:-}" in
  match) shift; cp_match "$@" ;;
  context) [ "$#" = 2 ] || cp_usage; cp_tree_rows 문맥 "$2" ;;
  patterns) [ "$#" = 2 ] || cp_usage; cp_tree_rows 경로 "$2" ;;
  check) [ "$#" = 1 ] || cp_usage; cp_check; exit $? ;;
  *) cp_usage ;;
esac
