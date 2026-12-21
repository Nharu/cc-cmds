#!/usr/bin/env bash
# fleet-close.sh — one cycle of the fleet's closing job: it closes the runs of
# this host that were abandoned, at most three of them.
#
#   fleet-close.sh [--run-root <dir>] [--pace-root <dir>] [--now <epoch>]
#
#   --run-root    default ${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/run
#   --pace-root   default ${FLEET_PACE_ROOT:-${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds/pace}
#   --now         default the current time; one value for the whole cycle
#
# WHICH RUNS. A run is closed when `fleet-census.sh` gives it the close verdict
# `닫음`, its deadline passed more than FLEET_CLOSE_GRACE_SECONDS ago, and its
# deadline is not before the moment this job first ran on this host
# (`close-armed-at`). The oldest deadlines go first, equal ones in byte order of
# the run id, and the cycle stops once it has closed FLEET_CLOSE_MAX_PER_CYCLE;
# the next cycle meets the others again. THE CAP COUNTS RUNS THAT CLOSED, not
# runs that were tried: a run that cannot be closed keeps its deadline and is
# met first in every cycle, so a few of those counted against the cap would keep
# every run behind them open for good.
#
# WHO CLOSES. This program writes nothing in a run directory or a ledger. It
# calls the gate copy the run itself is pinned to,
# `end-abandoned --cause 포기 --by-fleet`, and that gate reads the close verdict
# again before it writes. A copy too old to know `--by-fleet` refuses the
# argument with exit 2 and writes nothing; such a run stays open and is recorded.
#
# Files, all in the pace directory:
#   close.off        present, even empty: the job does nothing. Create it to
#                    switch the job off, remove it to switch it on again.
#   close-armed-at   the epoch of the first cycle, one line, written once. A run
#                    whose deadline passed before it is never closed here.
#   close-log.tsv    `# cc-fleet-close-log v1`, then one row per result, six
#                    tab-separated fields:
#                      <epoch> <UTC ISO 8601> <run id> <result> <reason|-> <detail|->
#                    The result is 닫음, 닫지않음 or 실패. A row that repeats the
#                    result and the reason of the same run's last row is not
#                    written, except 닫음.
#   close.lock/      this job's lock (mkdir), holding its pid
#
# EXIT: 0 the cycle ran, or was off, or another one is running · 1 the census or
# a file of the pace directory cannot be used · 2 a wrong argument.
#
# THE CENSUS TAKES TENS OF SECONDS on a host with a few hundred open runs, so
# this is a launchd job of its own and never a part of the sensor's tick, and it
# never holds `backlog.lock`.
#
# Compatibility: bash 3.2.

set -uo pipefail

readonly FLEET_CLOSE_GRACE_SECONDS=86400
readonly FLEET_CLOSE_MAX_PER_CYCLE=3

close_dir=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || exit 1
# shellcheck source=liveness.sh
. "$close_dir/liveness.sh" || exit 1

usage_error() {
  printf 'fleet-close.sh: %s\n' "$1" >&2
  printf 'usage: fleet-close.sh [--run-root <dir>] [--pace-root <dir>] [--now <epoch>]\n' >&2
  exit 2
}

close_log() { printf '%s [fleet-close] %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }

CLOSE_LOCK=""
close_unlock() {
  # Removes the lock this process took, and no other.
  [ -n "$CLOSE_LOCK" ] || return 0
  rm -rf "$CLOSE_LOCK"
  CLOSE_LOCK=""
}

close_lock_take() {
  # close_lock_take <pace-root> — 0 with the lock taken, 1 when another cycle
  # holds it, 2 when it cannot be made. A lock without a pid is one whose owner
  # is between the two writes, so it counts as held. A dead owner's lock is
  # broken once.
  local lock="$1/close.lock" pid="" try
  for try in 1 2; do
    if mkdir "$lock" 2>/dev/null; then
      CLOSE_LOCK=$lock
      printf '%s\n' "$$" > "$lock/pid" || return 2
      return 0
    fi
    [ -d "$lock" ] || return 2
    cc__file_bytes pid "$lock/pid"
    if [ "$try" = 2 ] || [ -z "$pid" ] || cc_pid_exists "$pid"; then
      close_log "다른 닫기 작업이 돌고 있어 이번 주기를 건너뛴다 — pid ${pid:-(없음)}"
      return 1
    fi
    close_log "죽은 닫기 작업의 락을 걷는다 — pid $pid"
    rm -rf "$lock"
  done
}

close_armed_into() {
  # close_armed_into <var> <pace-root> <now> — the epoch this job was switched on
  # at, written as <now> when the file is not there yet; empty when the file is
  # not one line of digits. The file is linked into place, so a value that is
  # already there is never replaced. Fails when it cannot be written.
  local __ca_f="$2/close-armed-at" __ca_t __ca_v=""
  if [ ! -e "$__ca_f" ] && [ ! -L "$__ca_f" ]; then
    __ca_t=$(mktemp "$2/.close-armed-at.XXXXXX") || return 1
    if ! printf '%s\n' "$3" > "$__ca_t"; then rm -f "$__ca_t"; return 1; fi
    ln "$__ca_t" "$__ca_f" 2>/dev/null || :
    rm -f "$__ca_t"
    [ -e "$__ca_f" ] || return 1
  fi
  cc__file_bytes __ca_v "$__ca_f"
  # Twelve digits are far past any epoch and stay inside the shell's integers.
  case "$__ca_v" in
    ''|*[!0123456789]*|?????????????*) printf -v "$1" '%s' "" ;;
    *) printf -v "$1" '%s' "$((10#$__ca_v))" ;;
  esac
}

close_record() {
  # close_record <pace-root> <now> <run id> <result> <reason> <detail> — one row
  # of `close-log.tsv`, unless the run's last row has the same result and reason.
  local file="$1/close-log.tsv" iso detail="${6:-}" last=""
  if [ ! -s "$file" ]; then
    printf '# cc-fleet-close-log v1\n' > "$file" \
      || { close_log "기록을 쓰지 못했다 — $3 $4 $5"; return 1; }
  fi
  if [ "$4" != 닫음 ]; then
    last=$(CLOSE_ID=$3 LC_ALL=C awk -F '\t' '
      $0 !~ /^#/ && ($3 "") == (ENVIRON["CLOSE_ID"] "") { l = $4 "\t" $5 }
      END { print l }' "$file")
    [ "$last" != "$4"$'\t'"$5" ] || return 0
  fi
  cc_epoch_to_iso_into iso "$2"
  detail=${detail//$'\t'/ }
  detail=${detail//$'\n'/ }
  detail=${detail//$'\r'/ }
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$2" "$iso" "$3" "$4" "${5:--}" "${detail:--}" >> "$file" \
    || { close_log "기록을 쓰지 못했다 — $3 $4 $5"; return 1; }
  close_log "$3 $4${5:+ ($5)}"
}

close_unreadable_reason() {
  # close_unreadable_reason <deadline> <ledger> <manifest> — why a run whose
  # close verdict is `판독불가` does not read, from the fields of its census row.
  local value
  if [ "$3" = - ]; then printf '매니페스트없음'; return 0; fi
  if [ "$1" = - ]; then
    cc__manifest_deadline_into value "$3"
    case "$value" in
      ''|없음|'(없음)') printf '마감없음' ;;
      *) printf '마감판독불가' ;;
    esac
    return 0
  fi
  if [ "$2" = - ]; then printf '원장없음'; return 0; fi
  printf '생존불명'
}

close_call_gate() {
  # close_call_gate <gate> <manifest> — the run's own gate, without a pipeline
  # variable of whoever started this job. Its stderr goes to a file in the lock.
  # The gate refuses a working directory outside the run's declared repositories
  # and launchd starts this job in `/`, so it is called from the manifest's
  # `origin-worktree`. When that directory is gone the gate says so itself.
  local wt
  wt=$(sed -n 's/.*[[:space:];]origin-worktree=\([^;]*\);*.*/\1/p' "$2" | sed -n '1p' | sed 's/[[:space:]]*$//')
  # shellcheck disable=SC2046  # the names are identifiers, one word each
  (
    [ -z "$wt" ] || cd -- "$wt" || :
    unset $(compgen -v CC_PIPELINE_)
    "$1" end-abandoned --manifest "$2" --cause 포기 --by-fleet
  ) < /dev/null > /dev/null 2> "$CLOSE_LOCK/stderr"
}

CLOSE_COUNT=0
close_one() {
  # close_one <pace-root> <now> <run id> <ledger> <manifest> <run-dir> — closes
  # one candidate and records what came of it. A run whose `done` is there after
  # the call is one more in CLOSE_COUNT, whatever the gate's exit status.
  local gate="$6/plugin/cc-cmds/orchestrator/gate.sh" ledger="$4" verdict rc=0 detail
  if [ ! -f "$gate" ] || [ ! -x "$gate" ]; then
    close_record "$1" "$2" "$3" 닫지않음 고정사본없음 ""
    return
  fi
  [ "$ledger" != - ] || ledger=""
  # The census may be a minute old: a run that came back to life since is left
  # to the next cycle.
  verdict=$(cc_run_close_verdict "$6" "$ledger" "$5" "$2") || verdict=""
  if [ "$verdict" != 닫음 ]; then
    close_log "$3 건너뜀 — 종결 판정이 ${verdict:-판독불가} 로 바뀌었다"
    return 0
  fi
  close_call_gate "$gate" "$5" || rc=$?
  [ ! -s "$6/done" ] || CLOSE_COUNT=$((CLOSE_COUNT + 1))
  detail=$(LC_ALL=C awk 'NF { l = $0 } END { print l }' "$CLOSE_LOCK/stderr")
  case "$rc" in
    0)
      if [ -s "$6/done" ]; then close_record "$1" "$2" "$3" 닫음 "" "$detail"
      else close_record "$1" "$2" "$3" 실패 done없음 "$detail"; fi ;;
    2)
      if LC_ALL=C grep -qF -e '--by-fleet)' "$gate"; then
        close_record "$1" "$2" "$3" 실패 호출오류 "$detail"
      else
        close_record "$1" "$2" "$3" 닫지않음 함대호출모름 "$detail"
      fi ;;
    3) close_record "$1" "$2" "$3" 닫지않음 게이트거절 "$detail" ;;
    *) close_record "$1" "$2" "$3" 실패 "게이트종료$rc" "$detail" ;;
  esac
}

main() {
  local state="${XDG_STATE_HOME:-$HOME/.local/state}/cc-cmds"
  local root="$state/run" pace="${FLEET_PACE_ROOT:-$state/pace}" now=""
  local rc=0 armed="" census head tab=$'\t' candidates="" failed=0
  local id live basis idle deadline close ledger manifest dir
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --run-root)
        [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error "--run-root 에 값이 없습니다"
        root=$2; shift 2 ;;
      --pace-root)
        [ "$#" -ge 2 ] && [ -n "$2" ] || usage_error "--pace-root 에 값이 없습니다"
        pace=$2; shift 2 ;;
      --now)
        [ "$#" -ge 2 ] || usage_error "--now 에 값이 없습니다"
        case "$2" in ''|*[!0123456789]*) usage_error "--now 가 10진 정수가 아닙니다 — $2" ;; esac
        now=$((10#$2)); shift 2 ;;
      *) usage_error "알 수 없는 인자입니다 — $1" ;;
    esac
  done
  [ -n "$now" ] || now=$(date -u +%s)

  mkdir -p "$pace" || { close_log "pace 폴더를 쓸 수 없다 — $pace"; return 1; }
  close_lock_take "$pace" || rc=$?
  case "$rc" in
    0) ;;
    1) return 0 ;;
    *) close_log "락을 만들지 못했다 — $pace/close.lock"; return 1 ;;
  esac

  if [ -e "$pace/close.off" ] || [ -L "$pace/close.off" ]; then
    close_log "close.off 가 있어 아무것도 하지 않는다"
    return 0
  fi

  close_armed_into armed "$pace" "$now" \
    || { close_log "활성화 시각을 쓰지 못했다 — $pace/close-armed-at"; return 1; }
  [ -n "$armed" ] \
    || close_log "close-armed-at 이 숫자 한 줄이 아니라서 이번 주기에는 닫지 않는다"

  census=$("$close_dir/fleet-census.sh" --run-root "$root" --now "$now") || rc=$?
  if [ "$rc" -ne 0 ]; then
    close_log "인구 조사가 실패했다 — 종료 코드 $rc"
    return 1
  fi
  head=${census%%$'\n'*}
  if [ "${head%%$'\t'*}" != 'cc-fleet-census v1' ]; then
    close_log "인구 조사의 머리 줄을 알 수 없다 — $head"
    return 1
  fi

  while IFS=$tab read -r id live basis idle deadline close ledger manifest dir; do
    [ -n "$dir" ] || continue
    case "$close" in
      판독불가)
        close_record "$pace" "$now" "$id" 닫지않음 \
          "$(close_unreadable_reason "$deadline" "$ledger" "$manifest")" "" || failed=1 ;;
      닫음)
        [ -n "$armed" ] || continue
        if [ "$deadline" -lt "$armed" ]; then
          close_record "$pace" "$now" "$id" 닫지않음 켜지기전마감 "" || failed=1
        elif [ "$((now - deadline))" -gt "$FLEET_CLOSE_GRACE_SECONDS" ]; then
          candidates="$candidates$deadline$tab$id$tab$ledger$tab$manifest$tab$dir"$'\n'
        fi ;;
    esac
  done <<EOF
$census
EOF

  [ -n "$candidates" ] || return "$failed"
  candidates=$(printf '%s' "$candidates" | LC_ALL=C sort -t "$tab" -k1,1n -k2,2)
  while IFS=$tab read -r deadline id ledger manifest dir; do
    [ "$CLOSE_COUNT" -lt "$FLEET_CLOSE_MAX_PER_CYCLE" ] || break
    close_one "$pace" "$now" "$id" "$ledger" "$manifest" "$dir" || failed=1
  done <<EOF
$candidates
EOF
  return "$failed"
}

trap close_unlock EXIT
main "$@"
