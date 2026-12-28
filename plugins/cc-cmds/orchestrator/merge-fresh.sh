#!/usr/bin/env bash
# merge-fresh.sh — is the head a merge would land still fresh against the base.
#
# The verdict (`merge_fresh_verdict`) answers whether the checks that ran on a
# head checked the tree the merge would produce: they did when the base tip is
# an ancestor of the head, or when every base commit the head lacks changed
# release metadata alone.
#
# GIT HISTORY ONLY. The verdict reads commits and the paths they changed. It
# reads no workflow result, no ledger and no GitHub base value, so a run with
# no check record and a repository whose workflows nobody touched read the same.
#
# SOURCED BY `run.sh` right after `liveness.sh`, and so by the gate, which
# sources `run.sh`. It may be sourced more than once in one shell, so nothing
# here is `readonly`: a second source would abort on a readonly name.
#
# Compatibility: bash 3.2 — no associative arrays, no `mapfile`, no `BASHPID`.

# ---------------------------------------------------------------------------
# The verdict
# ---------------------------------------------------------------------------

merge_fresh_release_paths() {
  # merge_fresh_release_paths <slug> — the repository's release metadata paths,
  # one per line; an entry ending in `/` is a directory prefix. Only
  # `Nharu/cc-cmds` has a list: there is no observation of which paths another
  # repository's release commits change, and a wrong list lets a stale merge
  # through where a missing list costs one rejoin. A repository with no list
  # takes the ancestor verdict alone.
  local s
  s=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')
  case "$s" in
    nharu/cc-cmds)
      printf '%s\n' 'CHANGELOG.md' 'plugins/cc-cmds/.claude-plugin/plugin.json' 'changelog.d/'
      ;;
  esac
  return 0
}

merge_fresh_path_listed() {
  # merge_fresh_path_listed <path> <list> — 0 when <path> is an entry of the
  # newline-separated <list>, or lies under one of its `/`-ended prefixes.
  local p=$1 e
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    case "$e" in
      */) case "$p" in "$e"*) return 0 ;; esac ;;
      *) if [ "$p" = "$e" ]; then return 0; fi ;;
    esac
  done <<EOF
$2
EOF
  return 1
}

merge_fresh_is_sha() {
  # merge_fresh_is_sha <value> — 0 for a 40-character lowercase hex sha.
  case "${1:-}" in
    *[!0123456789abcdef]*|'') return 1 ;;
  esac
  [ "${#1}" -eq 40 ]
}

merge_fresh_verdict() {
  # merge_fresh_verdict <dir> <slug> <base tip T> <head H> — one line
  # `<verdict>\t<reason>`, the verdict one of `포함`, `릴리스만`, `낡음`,
  # `미상`. Always 0: the verdict is the answer, and `미상` is how a failure to
  # read is said.
  #
  # IN THIS ORDER. (1) both are full shas whose objects are in the repository —
  # T missing says a fetch is needed; (2) `merge-base --is-ancestor T H`: 0 is
  # `포함`, 1 goes on, anything else is `미상`, because an exit other than 1
  # means the history could not be read and must not pass for "not an
  # ancestor"; (3) no release list is `낡음`; (4) every commit of
  # `rev-list T --not H` is compared with its first parent — no rename
  # tracking, NUL-separated, a root commit against the empty tree — and the
  # first path outside the list stops the walk as `낡음`. A commit that changed
  # no path is inside the list. Commit subjects are never read: a merge commit
  # titled as a release once changed other paths.
  local dir=$1 slug=$2 t=$3 h=$4 rc list commits c p1 tmp p bad=""
  if ! merge_fresh_is_sha "$t" || ! merge_fresh_is_sha "$h"; then
    printf '미상\t베이스 끝이나 HEAD 가 40자 sha 가 아니다\n'; return 0
  fi
  if ! (cd "$dir" 2>/dev/null && git cat-file -e "$t^{commit}" 2>/dev/null); then
    printf '미상\t베이스 끝 %s 의 객체가 없다 — fetch 가 필요하다\n' "$t"; return 0
  fi
  if ! (cd "$dir" 2>/dev/null && git cat-file -e "$h^{commit}" 2>/dev/null); then
    printf '미상\tHEAD %s 의 객체가 없다\n' "$h"; return 0
  fi
  rc=0
  (cd "$dir" && git merge-base --is-ancestor "$t" "$h" 2>/dev/null) || rc=$?
  case "$rc" in
    0) printf '포함\t베이스 끝이 HEAD 의 조상이다\n'; return 0 ;;
    1) ;;
    *) printf '미상\t조상 판정이 종료 코드 %s 로 끝났다\n' "$rc"; return 0 ;;
  esac
  list=$(merge_fresh_release_paths "$slug")
  if [ -z "$list" ]; then
    printf '낡음\t베이스 끝이 HEAD 의 조상이 아니고 이 레포에는 릴리스 경로 목록이 없다\n'; return 0
  fi
  if ! commits=$(cd "$dir" && git rev-list "$t" --not "$h" 2>/dev/null); then
    printf '미상\t빠진 커밋 목록을 읽지 못했다\n'; return 0
  fi
  tmp=$(mktemp "${TMPDIR:-/tmp}/merge-fresh.XXXXXX" 2>/dev/null) \
    || { printf '미상\t임시 파일을 만들지 못했다\n'; return 0; }
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    p1=$(cd "$dir" && git rev-parse --verify --quiet "$c^1" 2>/dev/null) || p1=""
    if [ -n "$p1" ]; then
      (cd "$dir" && git diff-tree --no-renames -r -z --name-only "$p1" "$c" > "$tmp" 2>/dev/null) || bad="read:$c"
    else
      (cd "$dir" && git diff-tree --root --no-commit-id --no-renames -r -z --name-only "$c" > "$tmp" 2>/dev/null) || bad="read:$c"
    fi
    [ -z "$bad" ] || break
    while IFS= read -r -d '' p; do
      [ -n "$p" ] || continue
      if ! merge_fresh_path_listed "$p" "$list"; then bad="path:$c:$p"; break; fi
    done < "$tmp"
    [ -z "$bad" ] || break
  done <<EOF
$commits
EOF
  rm -f "$tmp"
  case "$bad" in
    '') printf '릴리스만\t빠진 커밋이 모두 릴리스 경로만 바꿨다\n' ;;
    read:*) printf '미상\t커밋 %s 의 바뀐 경로를 읽지 못했다\n' "${bad#read:}" ;;
    path:*)
      # The reason goes into a ledger row, whose fields a `|` would split.
      bad=${bad#path:}
      bad=${bad//[|$'\t\n\r']/?}
      printf '낡음\t빠진 커밋 %s 가 릴리스 경로 밖의 %s 를 바꿨다\n' "${bad%%:*}" "${bad#*:}" ;;
  esac
  return 0
}
