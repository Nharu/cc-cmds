#!/usr/bin/env bash
# fleet-census.sh — one line per open run on this host, whatever repository or
# account it belongs to.
#
#   fleet-census.sh [--run-root <dir>] [--now <epoch>]
#
#   --run-root   default ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run
#   --now        default the current time; one value for the header and every row
#
# The first line is `cc-fleet-census v1<TAB><now>`. Each line after it is one
# directory of the run root, in byte order of its name, as nine tab-separated
# fields:
#
#   <run id> <liveness> <basis> <idle seconds|-> <deadline epoch|-> <close verdict> <ledger|-> <manifest|-> <run directory>
#
# The second to fourth fields are `cc_run_liveness`'s, the fifth is
# `cc_run_deadline_epoch`'s and the sixth is `cc_run_close_verdict`'s, all judged
# at the same <now>. The ledger and the manifest are the paths those judgements
# were given, so a caller that is about to close a run asks
# `cc_run_close_verdict` again with them rather than looking for its own.
# A changed or added field raises the version in the header line.
#
# EXIT: 0 the census was printed · 1 the run root cannot be read (nothing on
# stdout) · 2 a wrong argument, or no --now and a clock that does not print a
# decimal integer (nothing on stdout, one line on stderr).
#
# THE TIME GROWS WITH THE NUMBER OF OPEN RUNS, tens of seconds for a few
# hundred. DO NOT CALL THIS WHILE HOLDING THE BACKLOG LOCK
# (`pace/backlog.lock`), NOR INSIDE A FLEET SENSOR TICK: either would hold up
# every other caller for that long.
#
# A FINISHED RUN COSTS ONE FILE TEST. A directory whose `done` is not empty is
# skipped and its ledger is not opened. Every other directory is listed, also
# one whose name is not a run id and one whose ledger or manifest is not found;
# such a run never reads as `닫음`.
#
# NOTHING HERE WRITES, not even a temporary file.
#
# SOURCED, THIS FILE ONLY DEFINES ITS FUNCTIONS: `fleet.sh` reads a run's ledger
# through `census_ledger_into`, so both find the same one. The census runs and
# the shell options are set only when the file is executed.
#
# Compatibility: bash 3.2.

if [ "${BASH_SOURCE[0]}" = "$0" ]; then set -uo pipefail; fi

census_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=liveness.sh
. "$census_dir/liveness.sh"

census_usage_error() {
  printf 'fleet-census.sh: %s\n' "$1" >&2
  printf 'usage: fleet-census.sh [--run-root <dir>] [--now <epoch>]\n' >&2
  exit 2
}

is_readable_file() { [ -n "$1" ] && [ -f "$1" ] && [ -r "$1" ]; }

CENSUS_ENTRIES=()
census_list_entries() {
  # census_list_entries <root> — every entry of <root> into CENSUS_ENTRIES, in
  # byte order, names that begin with a dot included. The glob options and the
  # locale are put back before any predicate runs: the predicates' own globs and
  # the text tools they start must see what they see in every other caller.
  local had_lc="${LC_ALL+x}" old_lc="${LC_ALL-}"
  unset GLOBIGNORE GLOBSORT
  shopt -s dotglob nullglob
  LC_ALL=C
  CENSUS_ENTRIES=("$1"/*)
  if [ -n "$had_lc" ]; then LC_ALL=$old_lc; else unset LC_ALL; fi
  shopt -u dotglob nullglob
}

census_ledger_into() {
  # census_ledger_into <var> <run-dir> <name> — the run's ledger, or empty. The
  # first line of `ledger-path` is taken only when it names `<name>.md`: one
  # that names another file was edited by hand or points at another run.
  local __cl_p=""
  printf -v "$1" '%s' ""
  is_readable_file "$2/ledger-path" || return 0
  IFS= read -r __cl_p < "$2/ledger-path" || :
  [ "${__cl_p##*/}" = "$3.md" ] || return 0
  # A tab would split the row's field.
  case "$__cl_p" in *$'\t'*) return 0 ;; esac
  if is_readable_file "$__cl_p"; then printf -v "$1" '%s' "$__cl_p"; fi
}

census_manifest_into() {
  # census_manifest_into <var> <run-dir> <name> <ledger> — the run's manifest, or
  # empty: the last `manifest=` line of `seat-call`, else `<name>.plan.md` beside
  # the ledger that was found.
  local __cm_l __cm_p="" __cm_d
  printf -v "$1" '%s' ""
  if is_readable_file "$2/seat-call"; then
    while IFS= read -r __cm_l || [ -n "$__cm_l" ]; do
      case "$__cm_l" in manifest=*) __cm_p=${__cm_l#manifest=} ;; esac
      __cm_l=""
    done < "$2/seat-call"
  fi
  case "$__cm_p" in *$'\t'*) __cm_p="" ;; esac
  if is_readable_file "$__cm_p"; then printf -v "$1" '%s' "$__cm_p"; return 0; fi
  [ -n "$4" ] || return 0
  case "$4" in */*) __cm_d=${4%/*} ;; *) __cm_d=. ;; esac
  __cm_p="$__cm_d/$3.plan.md"
  if is_readable_file "$__cm_p"; then printf -v "$1" '%s' "$__cm_p"; fi
}

census_main() {
  local root="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run" now=""
  local entry name ledger manifest deadline rc close
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --run-root)
        [ "$#" -ge 2 ] && [ -n "$2" ] || census_usage_error "--run-root 에 값이 없습니다"
        root=$2; shift 2 ;;
      --now)
        [ "$#" -ge 2 ] || census_usage_error "--now 에 값이 없습니다"
        case "$2" in ''|*[!0123456789]*) census_usage_error "--now 가 10진 정수가 아닙니다 — $2" ;; esac
        now=$((10#$2)); shift 2 ;;
      *) census_usage_error "알 수 없는 인자입니다 — $1" ;;
    esac
  done
  if ! { [ -d "$root" ] && [ -r "$root" ] && [ -x "$root" ]; } \
     || ! root=$(CDPATH='' cd -- "$root" 2>/dev/null && pwd); then
    printf 'fleet-census.sh: run root 를 읽을 수 없습니다\n' >&2
    exit 1
  fi
  if [ -z "$now" ] && ! cc__fleet_now_into now; then
    printf 'fleet-census.sh: 시계가 10진 정수를 내지 않습니다\n' >&2
    exit 2
  fi
  root=${root%/}

  printf 'cc-fleet-census v1\t%s\n' "$now"
  census_list_entries "$root"
  [ "${#CENSUS_ENTRIES[@]}" -gt 0 ] || return 0
  for entry in "${CENSUS_ENTRIES[@]}"; do
    [ -d "$entry" ] || continue
    [ -s "$entry/done" ] && continue
    name=${entry##*/}
    case "$name" in
      *$'\t'*|*$'\n'*)
        printf 'fleet-census.sh: 이름에 탭이나 개행이 있어 싣지 않습니다 — %q\n' "$name" >&2
        continue ;;
    esac
    census_ledger_into ledger "$entry" "$name"
    census_manifest_into manifest "$entry" "$name" "$ledger"
    cc__run_liveness_eval "$entry" "$ledger" "$now"
    rc=0
    deadline=$(cc_run_deadline_epoch "$entry" "$manifest") || rc=$?
    close=$(cc__close_verdict_from "$CC__RL_VERDICT" "$CC__RL_BASIS" "$entry" "$ledger" \
      "$manifest" "$now" "$rc" "$deadline")
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$CC__RL_VERDICT" "$CC__RL_BASIS" \
      "$CC__RL_IDLE" "${deadline:--}" "$close" "${ledger:--}" "${manifest:--}" "$entry"
  done
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then census_main "$@"; fi
