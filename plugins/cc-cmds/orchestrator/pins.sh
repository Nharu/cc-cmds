#!/usr/bin/env bash
# pins.sh — one line per open run on this host: which plugin version it is
# pinned to and how far that is behind the newest release.
#
#   pins.sh [--fetch] [--all]
#
#   --fetch   fetch each source repository's base branch before reading it
#   --all     list finished runs (a `done` that is not empty) too
#
# The runs are the directories of ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run,
# in byte order of their names. The first line names the columns; each line after
# it is one run, as nine tab-separated fields:
#
#   런 id             the directory's name
#   세대              the current generation of the run's copy
#   고정 버전         that generation's version; `(고정 안 함)` with no `plugin-pin`,
#                     `미상` when the record names none
#   커밋              the first 9 digits of that generation's commit;
#                     `(미커밋)` as recorded, for a copy taken from a changed
#                     checkout; `-` when the record names none
#   최신 버전         the version of the newest release commit on the source's
#                     remote-tracking base branch, or `미상`
#   뒤처진 릴리스 수  how many release commits of that branch carry a higher
#                     version than the pinned one; `미상` when either is unknown.
#                     A version that left no such commit on the branch is not
#                     counted, so the number is a lower bound for every pin with
#                     such a version above it
#   follow            `릴리스` or `고정` as recorded at pin time, or `-`
#   마지막 결과       the last move attempt's result, or `-`
#   사유              the first that holds: `이전 형식` (the pin records no
#                     `follow`), `고정 그래프` (the fixed-graph driver wrote a
#                     `run` row in the ledger), the last attempt's reason, `-`
#
# A control character inside a recorded value is printed as a space.
#
# EXIT: 0 the list was printed, a fetch that was not done or failed included ·
# 1 the run root cannot be read · 2 a wrong argument.
#
# NOTHING IN A RUN IS WRITTEN, and no temporary file is made. `--fetch` moves the
# source repository's remote-tracking ref and `FETCH_HEAD` and adds the objects it
# receives, and git may start its automatic maintenance there afterwards; the
# repository's branches and checkout are not touched. Without `--fetch` nothing
# is read from the network, and the newest version is as old as that repository's
# last fetch.
#
# STDERR UNDER `--fetch` has one line for each repository, branch and URL that was
# not fetched. A run whose source is gone, or whose base branch is not known, has
# nothing to fetch and gets no line.
#
# Compatibility: bash 3.2.

set -uo pipefail

# An inherited one of these would answer for every source repository.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX GIT_SHALLOW_FILE

pins_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=pin.sh
. "$pins_dir/pin.sh"

PINS_UNKNOWN='미상'

usage_error() {
  printf 'pins.sh: %s\n' "$1" >&2
  printf 'usage: pins.sh [--fetch] [--all]\n' >&2
  exit 2
}

PINS_ENTRIES=()
pins_list_entries() {
  # pins_list_entries <root> — every entry of <root> into PINS_ENTRIES, in byte
  # order, names that begin with a dot included. The locale and the glob options
  # are put back before anything else runs.
  local had_lc="${LC_ALL+x}" old_lc="${LC_ALL-}"
  unset GLOBIGNORE GLOBSORT
  shopt -s dotglob nullglob
  LC_ALL=C
  PINS_ENTRIES=("$1"/*)
  if [ -n "$had_lc" ]; then LC_ALL=$old_lc; else unset LC_ALL; fi
  shopt -u dotglob nullglob
}

pins_is_version() {
  # pins_is_version <text> — rc 0 when `pin_version_gt` can compare it.
  [ "$1" = 0.0.0 ] || pin_version_gt "$1" 0.0.0
}

# --- the source repository, resolved once per `source` value -----------------

SRC_KEYS=(); SRC_TOPS=(); SRC_PREFIXES=()
pins_source_set() {
  # pins_source_set <source> — PINS_TOP and PINS_PREFIX: the repository's top
  # level and the plugin's path under it. PINS_TOP is empty when <source> is
  # empty, gone or not in a git repository.
  local src="$1" i=0
  PINS_TOP=""; PINS_PREFIX=""
  [ -n "$src" ] || return 0
  while [ "$i" -lt "${#SRC_KEYS[@]}" ]; do
    if [ "${SRC_KEYS[$i]}" = "$src" ]; then
      PINS_TOP=${SRC_TOPS[$i]}; PINS_PREFIX=${SRC_PREFIXES[$i]}
      return 0
    fi
    i=$((i + 1))
  done
  PINS_TOP=$(CDPATH='' cd -- "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-toplevel 2>/dev/null) || PINS_TOP=""
  if [ -n "$PINS_TOP" ]; then
    PINS_PREFIX=$(CDPATH='' cd -- "$src" 2>/dev/null && git --no-optional-locks rev-parse --show-prefix 2>/dev/null) || PINS_PREFIX=""
  fi
  SRC_KEYS[$i]=$src; SRC_TOPS[$i]=$PINS_TOP; SRC_PREFIXES[$i]=$PINS_PREFIX
}

pins_base_known() { [ -n "$1" ] && [ "$1" != '-' ]; }

# --- --fetch -----------------------------------------------------------------

FETCH_SEEN=()
pins_fetch_seen() {
  # pins_fetch_seen <key> — rc 0 when <key> was already recorded.
  local i=0
  while [ "$i" -lt "${#FETCH_SEEN[@]}" ]; do
    [ "${FETCH_SEEN[$i]}" != "$1" ] || return 0
    i=$((i + 1))
  done
  return 1
}

pins_fetch_run() {
  # pins_fetch_run <run-dir> <name> — fetch this run's base branch, once per
  # repository and branch. The URL the pin recorded is used only while `origin`
  # still resolves to it; a pin older than that record takes `origin` itself.
  # What was not fetched is one line on stderr, without the URL, a configuration
  # key (it can hold a URL) or git's own message. Each URL is checked before the
  # branch is looked up as already fetched, so that line does not depend on the
  # order of the runs.
  local pin="$1/plugin-pin" b url from top key why=""
  pin__kv_get_into "$pin" 'base-branch'; b=$PIN_KV
  pins_base_known "$b" || return 0
  pin__kv_get_into "$pin" 'source'; pins_source_set "$PIN_KV"
  top=$PINS_TOP
  [ -n "$top" ] || return 0
  pin__kv_get_into "$pin" 'origin-url'; url=$PIN_KV
  ! pins_fetch_seen "$top"$'\n'"$b"$'\n'"$url" || return 0
  FETCH_SEEN[${#FETCH_SEEN[@]}]="$top"$'\n'"$b"$'\n'"$url"
  from=$url
  PIN_REL_DETAIL=""
  case "$url" in
    '')
      from=origin
      [ "$(pin_origin_url "$top")" != '-' ] || why='원천 레포에 쓸 수 있는 origin 이 없음' ;;
    -*) why='고정할 때 적은 origin URL 이 없음' ;;
    *) pin__origin_same "$top" "$url" || why=$PIN_REL_DETAIL ;;
  esac
  if [ -z "$why" ]; then
    if ! key=$(pin__transport_key "$top"); then
      why='원천 레포의 설정을 읽지 못함'
    elif [ -n "$key" ]; then
      why='원천 레포의 설정이 전송 방식을 정함'
    fi
  fi
  if [ -n "$why" ]; then
    printf 'pins.sh: 가져오지 않았습니다 — %s: %s. 이미 있는 원격 추적 ref 로 냅니다\n' "$2" "$why" >&2
    return 0
  fi
  ! pins_fetch_seen "$top"$'\n'"$b" || return 0
  FETCH_SEEN[${#FETCH_SEEN[@]}]="$top"$'\n'"$b"
  pin__fetch_bounded "$top" "$b" "$from" \
    || printf 'pins.sh: 가져오지 못했습니다 — %s. 이미 있는 원격 추적 ref 로 냅니다\n' "$2" >&2
}

# --- the newest release, read once per repository, path and branch ------------

pins_git_local() {
  # pins_git_local <git argument>... — `pin__git_obj` with no way to the network:
  # in a partial clone a read of an object that is not there would fetch it. Such
  # a read fails instead. The empty protocol list stops a git too old to know the
  # first variable.
  GIT_NO_LAZY_FETCH=1 GIT_ALLOW_PROTOCOL='' pin__git_obj "$@"
}

REL_KEYS=(); REL_LATEST=(); REL_VERSIONS=()
pins_release_set() {
  # pins_release_set <top> <prefix> <branch> — PINS_LATEST gets the newest
  # release's version, or empty, and PINS_VERSIONS every release title's version.
  # The release is chosen as a move chooses it: the last first-parent commit that
  # touched `plugin.json` under a `chore(release): v…` title.
  local top="$1" pj="$2.claude-plugin/plugin.json" ref="refs/remotes/origin/$3" key i=0 out commit
  key="$1"$'\n'"$2"$'\n'"$3"
  while [ "$i" -lt "${#REL_KEYS[@]}" ]; do
    if [ "${REL_KEYS[$i]}" = "$key" ]; then
      PINS_LATEST=${REL_LATEST[$i]}; PINS_VERSIONS=${REL_VERSIONS[$i]}
      return 0
    fi
    i=$((i + 1))
  done
  PINS_LATEST=""; PINS_VERSIONS=""
  # `--grep` matches any line of a message, so the title is asked again.
  out=$(CDPATH='' cd -- "$top" 2>/dev/null \
    && pins_git_local log --no-show-signature --first-parent --basic-regexp --grep='^chore(release): v' \
         --format='%H %s' "$ref" -- "$pj" 2>/dev/null \
    | awk 'index($0, $1 " chore(release): v") == 1 {
        if (!d) { print $1; d = 1 }
        v = substr($3, 2)
        if (v ~ /^[0-9]+\.[0-9]+\.[0-9]+$/) print v
      }') || out=""
  if [ -n "$out" ]; then
    commit=${out%%$'\n'*}
    case "$out" in *$'\n'*) PINS_VERSIONS=${out#*$'\n'} ;; esac
    PINS_LATEST=$(CDPATH='' cd -- "$top" 2>/dev/null && pins_git_local cat-file blob "$commit:$pj" 2>/dev/null \
      | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | sed -n '1p') || PINS_LATEST=""
  fi
  REL_KEYS[$i]=$key; REL_LATEST[$i]=$PINS_LATEST; REL_VERSIONS[$i]=$PINS_VERSIONS
}

pins_behind_set() {
  # pins_behind_set <pinned version> — PINS_BEHIND: how many of PINS_VERSIONS are
  # higher.
  local v n=0
  # Each word is digits and dots, so the split needs no quoting.
  for v in $PINS_VERSIONS; do
    ! pin_version_gt "$v" "$1" || n=$((n + 1))
  done
  PINS_BEHIND=$n
}

# --- the ledger's `run` rows --------------------------------------------------

pins_fixed_graph() {
  # pins_fixed_graph <run-dir> <name> — rc 0 when any `run` row of the run's
  # ledger has a `베이스 청결` field, which only the fixed-graph driver writes.
  # Every `run` row is asked because the gate can open the run and write its own
  # row before the driver starts. The field is matched by its head, so the same
  # words inside another field's value do not count. The first line of
  # `ledger-path` is taken only when it names `<name>.md`.
  local p=""
  [ -f "$1/ledger-path" ] && [ -r "$1/ledger-path" ] || return 1
  IFS= read -r p < "$1/ledger-path" || :
  [ "${p##*/}" = "$2.md" ] || return 1
  [ -f "$p" ] && [ -r "$p" ] || return 1
  # On stdin, because awk reads a path operand that holds `=` as an assignment.
  LC_ALL=C awk -F ' [|] ' '
    $1 == "- `run`" {
      for (i = 2; i <= NF; i++) if (index($i, "베이스 청결=") == 1) { found = 1; exit }
    }
    END { exit !found }' < "$p" 2>/dev/null
}

# --- one run -------------------------------------------------------------------

pins_row() {
  # pins_row <run-dir> <name>
  local rd="$1" pin="$1/plugin-pin" cur version commit latest behind follow result reason b f
  pin__generation_set "$rd"
  cur="$rd/plugin-generation"
  [ -f "$cur" ] || cur=$pin
  pin__kv_get_into "$cur" 'version'; version=$PIN_KV
  pin__kv_get_into "$cur" 'commit'; commit=$PIN_KV
  case "$commit" in
    '(미커밋)') ;;
    ''|*[!0-9a-f]*) commit='-' ;;
    *) commit=${commit:0:9} ;;
  esac
  if [ ! -f "$pin" ]; then version='(고정 안 함)'
  else
    case "$version" in ''|-|'(미상)') version=$PINS_UNKNOWN ;; esac
  fi

  latest=$PINS_UNKNOWN; behind=$PINS_UNKNOWN
  pin__kv_get_into "$pin" 'base-branch'; b=$PIN_KV
  if pins_base_known "$b"; then
    pin__kv_get_into "$pin" 'source'; pins_source_set "$PIN_KV"
    if [ -n "$PINS_TOP" ]; then
      pins_release_set "$PINS_TOP" "$PINS_PREFIX" "$b"
      if [ -n "$PINS_LATEST" ]; then
        latest=$PINS_LATEST
        if pins_is_version "$version"; then
          pins_behind_set "$version"; behind=$PINS_BEHIND
        fi
      fi
    fi
  fi

  pin__kv_get_into "$pin" 'follow'; follow=$PIN_KV
  pin__kv_get_into "$rd/repin.state" 'result'; result=$PIN_KV
  if [ -z "$follow" ]; then reason='이전 형식'
  elif pins_fixed_graph "$rd" "$2"; then reason='고정 그래프'
  else pin__kv_get_into "$rd/repin.state" 'reason'; reason=$PIN_KV
  fi

  printf '%s\t%s' "$2" "$PIN_GEN"
  for f in "$version" "$commit" "$latest" "$behind" "${follow:--}" "${result:--}" "${reason:--}"; do
    printf '\t%s' "${f//[[:cntrl:]]/ }"
  done
  printf '\n'
}

main() {
  local root="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run" fetch=0 all=0 entry name
  local -a dirs
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --fetch) fetch=1 ;;
      --all) all=1 ;;
      *) usage_error "알 수 없는 인자입니다 — $1" ;;
    esac
    shift
  done
  if ! { [ -d "$root" ] && [ -r "$root" ] && [ -x "$root" ]; } \
     || ! root=$(CDPATH='' cd -- "$root" 2>/dev/null && pwd); then
    printf 'pins.sh: 런 루트를 읽을 수 없습니다\n' >&2
    exit 1
  fi

  printf '런 id\t세대\t고정 버전\t커밋\t최신 버전\t뒤처진 릴리스 수\tfollow\t마지막 결과\t사유\n'
  pins_list_entries "$root"
  [ "${#PINS_ENTRIES[@]}" -gt 0 ] || return 0
  dirs=()
  for entry in "${PINS_ENTRIES[@]}"; do
    [ -d "$entry" ] || continue
    [ "$all" = 1 ] || [ ! -s "$entry/done" ] || continue
    name=${entry##*/}
    case "$name" in
      *[[:cntrl:]]*)
        printf 'pins.sh: 이름에 제어 문자가 있어 싣지 않습니다 — %q\n' "$name" >&2
        continue ;;
    esac
    dirs[${#dirs[@]}]=$entry
  done
  [ "${#dirs[@]}" -gt 0 ] || return 0
  # Every fetch is before the first read: a release list is read once and kept.
  if [ "$fetch" = 1 ]; then
    for entry in "${dirs[@]}"; do pins_fetch_run "$entry" "${entry##*/}"; done
  fi
  for entry in "${dirs[@]}"; do pins_row "$entry" "${entry##*/}"; done
  return 0
}

main "$@"
